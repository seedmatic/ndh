import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class FindInstalledSystemTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.work = Path(self.tmp.name).resolve()
        self.root = self.work / "sysroot"
        self.closure = "/nix/store/installed-nixos-system-kiwi"
        self.system = self.root / self.closure.lstrip("/")
        self.system.mkdir(parents=True)
        for entry in ("init", "prepare-root"):
            (self.system / entry).write_text("#!/bin/sh\n")
            (self.system / entry).chmod(0o755)
        self.modules = self.system / "kernel-modules/lib/modules/test-kernel"
        self.modules.mkdir(parents=True)
        self.profiles = self.root / "nix/var/nix/profiles"
        self.profiles.mkdir(parents=True)
        (self.profiles / "system-7-link").symlink_to(
            "../../../store/installed-nixos-system-kiwi"
        )
        (self.profiles / "system").symlink_to("system-7-link")

        self.bin = self.work / "bin"
        self.bin.mkdir()
        # Fixture resolver; production uses NixOS's resolve-in-root.
        (self.bin / "resolve-in-root").write_text(
            f"#!{sys.executable}\n"
            "from pathlib import Path\n"
            "import sys\n"
            "root = Path(sys.argv[1])\n"
            "try:\n"
            "    target = (root / sys.argv[2].lstrip('/')).resolve(strict=True)\n"
            "    print('/' + str(target.relative_to(root)))\n"
            "except (OSError, ValueError) as error:\n"
            "    print(error, file=sys.stderr)\n"
            "    sys.exit(1)\n"
        )
        (self.bin / "uname").write_text("#!/bin/sh\nprintf 'test-kernel\\n'\n")
        for tool in self.bin.iterdir():
            tool.chmod(0o755)

        self.state = self.work / "nixos-closure"
        self.conf = self.work / "switch-root.conf"
        script = Path(__file__).with_name("find-system.sh").read_text()
        self.script = self.work / "find-system.sh"
        self.script.write_text(
            script.replace("/sysroot", str(self.root))
            .replace("/nixos-closure", str(self.state))
            .replace("/etc/switch-root.conf", str(self.conf))
        )

    def run_selector(self):
        return subprocess.run(
            ["bash", str(self.script)],
            env={**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
        )

    def test_selects_installed_generation_without_netboot_closure(self):
        result = self.run_selector()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(os.readlink(self.state), self.closure)
        self.assertEqual(self.conf.read_text(), "NEW_INIT=\n")
        self.assertIn(f"booting installed system {self.closure}", result.stderr)

    def test_missing_profile_fails_without_switch_root_state(self):
        (self.profiles / "system").unlink()
        result = self.run_selector()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Cannot resolve installed profile", result.stderr)
        self.assertFalse(self.state.is_symlink())
        self.assertFalse(self.conf.exists())

    def test_non_store_profile_is_rejected(self):
        (self.profiles / "system").unlink()
        (self.root / "etc").mkdir()
        (self.profiles / "system").symlink_to("../../../../etc")
        result = self.run_selector()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not point to a store root", result.stderr)
        self.assertFalse(self.conf.exists())

    def test_incomplete_installed_closure_is_rejected(self):
        for entry in ("init", "prepare-root"):
            with self.subTest(entry=entry):
                path = self.system / entry
                path.unlink()
                result = self.run_selector()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"missing {entry}", result.stderr)
                self.assertFalse(self.conf.exists())
                path.write_text("#!/bin/sh\n")
                path.chmod(0o755)

    def test_incompatible_kernel_is_reported_without_switch_root(self):
        self.modules.rmdir()
        result = self.run_selector()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no modules for running kernel test-kernel", result.stderr)
        self.assertFalse(self.state.is_symlink())
        self.assertFalse(self.conf.exists())

    def test_non_executable_init_is_rejected(self):
        (self.system / "init").chmod(0o644)
        result = self.run_selector()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no executable init", result.stderr)
        self.assertFalse(self.conf.exists())


if __name__ == "__main__":
    unittest.main()
