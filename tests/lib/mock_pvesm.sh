#!/usr/bin/env bash
# Shared pvesm mock: images storage, snippets, and path resolution for provision tests.
case "$1" in
  status)
    if [[ "${2:-}" == --content ]]; then
      if [[ "${3:-}" == snippets ]]; then
        printf '%s\n' 'Name Type Status'
        printf '%s\n' 'local dir active'
        exit 0
      fi
      printf '%s\n' 'Name Type Status'
      printf '%s\n' 'local-lvm lvmthin active'
      exit 0
    fi
    printf '%s\n' 'Name Type Status Total Used Available %'
    printf '%s\n' 'local-lvm lvmthin active 10000000 1000 9000000 1%'
    exit 0
    ;;
  path)
    case "$2" in
      local:snippets/*)
        root="${PVEOSI_MOCK_SNIPPET_ROOT:-/tmp}"
        printf '%s/snippets/%s\n' "$root" "${2#local:snippets/}"
        exit 0
        ;;
    esac
    exit 98
    ;;
esac
exit 98