import importlib.util
import tempfile
import unittest
from pathlib import Path

BASE = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("image_catalog", BASE / "lib/image_catalog.py")
catalog = importlib.util.module_from_spec(spec)
spec.loader.exec_module(catalog)


class CatalogTests(unittest.TestCase):
    def test_nine_entries(self):
        actual = catalog.load_catalog(BASE / "catalog/os-images.tsv")
        self.assertEqual(len(actual), 9)
        self.assertEqual(len({e[0] for e in actual}), 9)

    def test_ubuntu_2604_catalog_row(self):
        entries = catalog.load_catalog(BASE / "catalog/os-images.tsv")
        row = next(e for e in entries if e[0] == "ubuntu-26.04")
        self.assertEqual(row[1], "Ubuntu 26.04 LTS (Resolute Raccoon)")
        self.assertEqual(row[3], "https://cloud-images.ubuntu.com/releases/resolute/release")
        self.assertEqual(row[4], "ubuntu-26.04-server-cloudimg-amd64.img")
        self.assertEqual(row[5], "SHA256SUMS")
        self.assertEqual(row[6], "sha256")

    def test_ubuntu_menu_order(self):
        ubuntu = [e[0] for e in catalog.load_catalog(BASE / "catalog/os-images.tsv") if e[0].startswith("ubuntu-")]
        self.assertEqual(ubuntu, ["ubuntu-22.04", "ubuntu-24.04", "ubuntu-26.04"])

    def test_ubuntu_2604_manifest_digest_lookup(self):
        entries = catalog.load_catalog(BASE / "catalog/os-images.tsv")
        ubuntu = next(e for e in entries if e[0] == "ubuntu-26.04")
        _, _, _, _, image, _, algo = ubuntu
        with tempfile.TemporaryDirectory() as d:
            manifest = Path(d) / "SHA256SUMS"
            manifest.write_text("3deac6366b7ab3a2f0c60e96292362ec707ea245c8a5d3cbdff02f5afaa6f1c0 *" + image + "\n")
            self.assertEqual(
                catalog.find_digest(manifest, image, algo),
                "3deac6366b7ab3a2f0c60e96292362ec707ea245c8a5d3cbdff02f5afaa6f1c0",
            )

    def test_gnu_manifest(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'sums'
            f.write_text('f'*64 + ' *rocky.qcow2\n')
            self.assertEqual(catalog.find_digest(f, 'rocky.qcow2', 'sha256'), 'f'*64)

    def test_almalinux_single_space_manifest(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'sums'
            f.write_text('a'*64 + '  AlmaLinux-9-GenericCloud-latest.x86_64.qcow2\n')
            self.assertEqual(
                catalog.find_digest(f, 'AlmaLinux-9-GenericCloud-latest.x86_64.qcow2', 'sha256'),
                'a'*64,
            )

    def test_bsd_manifest(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'sums'
            f.write_text('SHA256 (rocky.qcow2) = ' + 'a'*64 + '\n')
            self.assertEqual(catalog.find_digest(f, 'rocky.qcow2', 'sha256'), 'a'*64)

    def test_conflicting_hashes_fail(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'sums'
            f.write_text('a'*64 + '  linux.img\n' + 'b'*64 + '  linux.img\n')
            with self.assertRaises(ValueError):
                catalog.find_digest(f, 'linux.img', 'sha256')

    def test_missing_hash_fails(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'sums'
            f.write_text('a'*64 + '  wrong.img\n')
            with self.assertRaises(ValueError):
                catalog.find_digest(f, 'linux.img', 'sha256')

    def test_invalid_url_fails(self):
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / 'catalog'
            f.write_text('bad|Bad OS|debian|http://unsafe/|img.qcow2|SUMS|sha256\n')
            with self.assertRaises(ValueError):
                catalog.load_catalog(f)


if __name__ == '__main__':
    unittest.main()
