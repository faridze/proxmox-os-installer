# shellcheck shell=bash
# Interactive prompts (two-level OS menu, storage/bridge discovery)
# Sets catalog globals in the sourcing installer: OS_ID, OS_LABEL, DEFAULT_USER, BASE_URL, IMAGE_FILE, SUMS_FILE, ALGO.

select_os_entry() {
  local -a families=() family_line family_key family_label
  mapfile -t family_lines < <(python3 "$CHECKER" distro-groups "$CATALOG")
  for family_line in "${family_lines[@]}"; do
    IFS='|' read -r family_key family_label _family_count <<< "$family_line"
    families+=("$family_key")
    printf '%2d) %s\n' "${#families[@]}" "$family_label"
  done
  local distro_pick
  distro_pick="$(ask 'Select distribution number' '1')"
  int_range "$distro_pick" 'Distribution' 1 "${#families[@]}"
  family_key="${families[$((10#$distro_pick - 1))]}"
  mapfile -t version_entries < <(grep -vE '^(#|[[:space:]]*$)' "$CATALOG" | grep "^${family_key}-")
  local i
  for i in "${!version_entries[@]}"; do
    IFS='|' read -r _ ver_label _ _ _ _ _ <<< "${version_entries[$i]}"
    printf '%2d) %s\n' "$((i + 1))" "$ver_label"
  done
  local ver_pick
  ver_pick="$(ask 'Select version number' '1')"
  int_range "$ver_pick" 'Version' 1 "${#version_entries[@]}"
  # shellcheck disable=SC2034 # consumed by bin/proxmox-os-installer after source
  IFS='|' read -r OS_ID OS_LABEL DEFAULT_USER BASE_URL IMAGE_FILE SUMS_FILE ALGO <<< "${version_entries[$((10#$ver_pick - 1))]}"
}

pick_storage() {
  printf '\nActive storages supporting VM images:\n'
  local default
  default="$(python3 "$PREFLIGHT" default-storage 2>/dev/null || printf 'local-lvm')"
  while IFS='|' read -r name typ avail; do
    printf '  - %s (%s, ~%s GiB free)\n' "$name" "$typ" "$avail"
  done < <(python3 "$PREFLIGHT" list-storages 2>/dev/null || true)
  STORAGE="$(ask 'Target storage (images + cloud-init)' "$default")"
  [[ "$STORAGE" =~ ^[a-zA-Z][a-zA-Z0-9_.-]*$ ]] || error 'Invalid storage ID.'
  if ! python3 "$PREFLIGHT" storage-validate "$STORAGE" "$DISK_GIB" 2> >(cat >&2); then
    error "Storage $STORAGE failed preflight validation."
  fi
}

pick_console_mode() {
  printf '\nProxmox console (Display settings):\n'
  printf '  1) Serial console — current cloud-image default (qm terminal / serial0)\n'
  printf '  2) Standard VGA — Proxmox noVNC graphical console\n'
  local pick
  pick="$(ask 'Select console mode' '1')"
  case "$pick" in
    1)
      export CONSOLE_MODE=serial VGA_MODE=serial0 SERIAL0_MODE=socket
      ;;
    2)
      export CONSOLE_MODE=vga VGA_MODE=std
      printf '%s\n' 'Note: many Debian/Ubuntu cloud images print boot/login to serial only.'
      printf '%s\n' 'Standard VGA may stay blank without extra guest configuration.'
      printf '%s\n' 'Graphical login is not verified by this installer.'
      if ask_yes 'Keep Serial Port 0 for troubleshooting (recommended)' y; then
        export SERIAL0_MODE=socket
      else
        export SERIAL0_MODE=
      fi
      ;;
    *) error 'Invalid console mode.' ;;
  esac
}

pick_bridge() {
  local default
  default="$(python3 "$PREFLIGHT" default-bridge 2>/dev/null || printf 'vmbr0')"
  BRIDGE="$(ask 'Network bridge' "${default:-vmbr0}")"
  [[ "$BRIDGE" =~ ^[a-zA-Z0-9_.:-]+$ ]] || error 'Invalid network bridge.'
  python3 "$PREFLIGHT" bridge-exists "$BRIDGE" || error "Bridge $BRIDGE not found."
}

configure_ssh_password_login() {
  pveosi_require_snippet_storage "${CREATED:-0}"
  if [[ "$USERNAME" != root ]]; then
    if ask_yes 'Use root instead of the chosen user for SSH password login (changes cloud-init account)' n; then
      USERNAME=root
    fi
  fi
  if [[ "$USERNAME" == root ]]; then
    if ask_yes 'Allow direct root SSH login with password (higher security risk)' n; then
      ROOT_PASSWORD_LOGIN=1
      SSH_PASSWORD_LOGIN=1
    else
      printf 'Direct root password SSH was not enabled. Console password remains available.\n'
      SSH_PASSWORD_LOGIN=0
      return 0
    fi
  else
    SSH_PASSWORD_LOGIN=1
  fi
}

collect_password_interactive() {
  read -rsp 'Login password: ' PASSWORD || error 'Input cancelled.'
  printf '\n'
  [[ -n "$PASSWORD" ]] || error 'Password cannot be empty.'
  read -rsp 'Confirm password: ' PASSWORD_CONFIRM || error 'Input cancelled.'
  printf '\n'
  [[ "$PASSWORD" == "$PASSWORD_CONFIRM" ]] || error 'Passwords do not match.'
  unset PASSWORD_CONFIRM
  printf 'Note: password may appear briefly in process listings while being applied; SSH keys are preferred.\n'
  printf 'Note: many cloud images disable password-based SSH; console/VNC may still work.\n'
}

collect_auth() {
  USERNAME="$(ask 'Cloud-init username' "$DEFAULT_USER")"
  [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,30}$ ]] || error 'Invalid username.'
  SSH_PUBKEY="$(ask 'SSH public key file or inline key (blank = no key)' '')"
  if [[ -n "$SSH_PUBKEY" ]]; then
    if [[ -f "$SSH_PUBKEY" && -r "$SSH_PUBKEY" ]]; then
      python3 "$PREFLIGHT" ssh-validate-file "$SSH_PUBKEY" >/dev/null || error 'Invalid SSH public key file.'
    else
      if (( DRY_RUN == 1 )); then
        python3 "$PREFLIGHT" ssh-validate-line "$SSH_PUBKEY" >/dev/null || error 'Invalid inline SSH public key.'
        SSH_INLINE_VALIDATED=1
        SSH_PUBKEY=""
      else
        TMP_SSH="$(mktemp)"
        chmod 0600 "$TMP_SSH"
        python3 "$PREFLIGHT" ssh-validate-line "$SSH_PUBKEY" > "$TMP_SSH" || error 'Invalid inline SSH public key.'
        SSH_PUBKEY="$TMP_SSH"
      fi
    fi
  fi
  PASSWORD_SET=0
  SSH_PASSWORD_LOGIN=0
  ROOT_PASSWORD_LOGIN=0

  local ssh_default=n
  if [[ -z "$SSH_PUBKEY" && "$SSH_INLINE_VALIDATED" == 0 ]]; then ssh_default=y; fi
  local want_ssh_pw=n
  if ask_yes 'Enable SSH password login at FIRST BOOT (requires snippets storage)' "$ssh_default"; then
    want_ssh_pw=y
  fi
  if [[ "$want_ssh_pw" == y ]]; then
    configure_ssh_password_login
  fi

  if [[ -z "$SSH_PUBKEY" && "$SSH_INLINE_VALIDATED" == 0 ]]; then
    PASSWORD_SET=1
    collect_password_interactive
  elif (( SSH_PASSWORD_LOGIN == 1 )); then
    PASSWORD_SET=1
    collect_password_interactive
  elif ask_yes 'Also set console login password' n; then
    PASSWORD_SET=1
    collect_password_interactive
  fi
}

pick_snippet_storage() {
  local -a candidates=()
  local entry default=""
  mapfile -t candidates < <(pveosi_list_snippet_storages)
  if (( ${#candidates[@]} == 0 )); then
    pveosi_snippets_missing_error "${CREATED:-0}"
  fi
  printf 'Storages supporting Cloud-Init snippets: %s\n' "${candidates[*]}"
  default="${candidates[0]}"
  for entry in "${candidates[@]}"; do
    if [[ "$entry" == local ]]; then default=local; break; fi
  done
  SNIPPET_STORAGE="$(ask 'Storage for persistent Cloud-Init user-data snippet' "$default")"
  for entry in "${candidates[@]}"; do
    if [[ "$SNIPPET_STORAGE" == "$entry" ]]; then return 0; fi
  done
  error 'Selected snippets storage is not active or does not support snippets.'
}

print_summary() {
  printf '\n--------- VM SUMMARY ---------\n'
  printf 'OS: %s\nVM: %s (%s)\nCPU: %s\nRAM: %s GiB\nDisk: %s GiB @ %s\nNIC: %s\nIP: %s\nUser: %s\n' \
    "$OS_LABEL" "$VMID" "$VM_NAME" "$CORES" "$RAM_GIB" "$DISK_GIB" "$STORAGE" "$NIC" "$IP_CONFIG" "$USERNAME"
  if [[ -n "$SSH_PUBKEY" || "${SSH_INLINE_VALIDATED:-0}" == 1 ]]; then
    printf 'SSH key: configured\n'
  else
    printf 'SSH key: none\n'
  fi
  printf 'Console: %s\n' "${CONSOLE_MODE:-serial}"
  printf 'Password set: %s\n' "$PASSWORD_SET"
  if [[ -n "${SNIPPET_STORAGE:-}" ]]; then
    printf 'Cloud-Init snippets storage: %s (guest agent + optional SSH tweaks)\n' "$SNIPPET_STORAGE"
  elif (( DRY_RUN == 1 )); then
    printf 'Cloud-Init snippets storage: not required for dry-run\n'
  else
    printf 'Cloud-Init snippets storage: (not selected)\n'
  fi
  if (( SSH_PASSWORD_LOGIN == 1 )); then
    printf 'SSH password login: YES (first boot only)\n'
    printf 'Root password SSH login: %s\n' "$([[ "$ROOT_PASSWORD_LOGIN" == 1 ]] && printf YES || printf NO)"
  else
    printf 'SSH password login: not enabled by installer\n'
  fi
  printf '%s\n' '------------------------------'
}
