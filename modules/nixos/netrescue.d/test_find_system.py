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

    def test_installed_modules_need_not_match_rescue_kernel(self):
        self.modules.rmdir()
        (self.modules.parent / "installed-kernel").mkdir()
        result = self.run_selector()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(os.readlink(self.state), self.closure)
        self.assertEqual(self.conf.read_text(), "NEW_INIT=\n")

    def test_non_executable_init_is_rejected(self):
        (self.system / "init").chmod(0o644)
        result = self.run_selector()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no executable init", result.stderr)
        self.assertFalse(self.conf.exists())

    def prepare_payload(self, version="test-kernel"):
        self.payload = self.work / "payload"
        modules = self.payload / "kernel-modules/lib/modules" / version
        modules.mkdir(parents=True)
        (modules / "rescue.ko").write_text("rescue module")
        (self.payload / "kernel").write_text("rescue kernel")
        self.run = self.root / "run"
        self.run.mkdir()
        (self.run / "current-system").symlink_to(self.closure)
        (self.run / "booted-system").symlink_to(self.closure)
        self.cmdline = self.work / "cmdline"
        self.cmdline.write_text("init=/nix/store/new-netrescue/init console=ttyS0\n")
        script = Path(__file__).with_name("prepare-kernel.sh").read_text()
        self.prepare_script = self.work / "prepare-kernel.sh"
        self.prepare_script.write_text(
            script.replace("/sysroot", str(self.root))
            .replace("/nixos-closure", str(self.state))
            .replace("/proc/cmdline", str(self.cmdline))
        )
        result = self.run_selector()
        self.assertEqual(result.returncode, 0, result.stderr)

    def run_prepare(self):
        return subprocess.run(
            ["bash", str(self.prepare_script), str(self.payload)],
            env={**os.environ, "PATH": f"{self.bin}:{os.environ['PATH']}"},
            capture_output=True,
            text=True,
        )

    def test_retains_rescue_modules_and_installed_userspace_without_store_changes(self):
        (self.modules / "installed.ko").write_text("installed module")
        self.prepare_payload()
        result = self.run_prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        runtime = self.run / "ndh-netrescue"
        view = runtime / "booted-system"
        self.assertEqual(os.readlink(self.run / "current-system"), self.closure)
        self.assertEqual(
            os.readlink(self.run / "booted-system"), "/run/ndh-netrescue/booted-system"
        )
        self.assertEqual(os.readlink(view / "init"), f"{self.closure}/init")
        self.assertEqual(
            os.readlink(view / "kernel-modules"),
            "/run/ndh-netrescue/kernel/kernel-modules",
        )
        self.assertEqual(
            os.readlink(view / "kernel"), "/run/ndh-netrescue/kernel/kernel"
        )
        self.assertEqual((view / "kernel-params").read_text(), self.cmdline.read_text())
        self.assertFalse((view / "initrd").is_symlink())
        source_module = self.payload / "kernel-modules/lib/modules/test-kernel/rescue.ko"
        source_module.unlink()
        self.assertEqual(
            (runtime / "kernel/kernel-modules/lib/modules/test-kernel/rescue.ko").read_text(),
            "rescue module",
        )
        self.assertEqual((self.modules / "installed.ko").read_text(), "installed module")
        self.assertFalse((self.modules / "rescue.ko").exists())

    def test_mismatched_rescue_payload_fails_before_replacing_booted_system(self):
        self.prepare_payload(version="wrong-rescue-kernel")
        result = self.run_prepare()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Rescue payload has no modules for running kernel", result.stderr)
        self.assertEqual(os.readlink(self.run / "booted-system"), self.closure)

    def test_skips_efi_seed_with_runtime_override_without_changing_installed_unit(self):
        self.prepare_payload()
        installed_unit = self.root / "etc/systemd/system/systemd-boot-random-seed.service"
        installed_unit.parent.mkdir(parents=True)
        original = "[Service]\nExecStart=bootctl --graceful random-seed\n"
        installed_unit.write_text(original)
        result = self.run_prepare()
        self.assertEqual(result.returncode, 0, result.stderr)
        override = (
            self.run
            / "systemd/system/systemd-boot-random-seed.service.d/90-ndh-netrescue.conf"
        )
        self.assertEqual(
            override.read_text(),
            "[Unit]\nConditionPathExists=!/run/ndh-netrescue/booted-system\n",
        )
        self.assertTrue((self.run / "ndh-netrescue/booted-system").is_dir())
        self.assertEqual(installed_unit.read_text(), original)
        self.assertFalse(
            (self.run / "systemd/system/systemd-random-seed.service.d").exists()
        )


class MaterializeKernelTests(unittest.TestCase):
    def test_copies_runtime_modules_without_header_links_or_store_symlinks(self):
        with tempfile.TemporaryDirectory() as tmp:
            work = Path(tmp).resolve()
            tree = work / "tree/lib/modules/rescue-version"
            tree.mkdir(parents=True)
            source = work / "module-source"
            source.mkdir()
            (source / "rescue.ko").write_text("runtime module")
            (tree / "kernel").symlink_to(source)
            (tree / "modules.dep").write_text("kernel/rescue.ko:\n")
            headers = work / "headers"
            headers.mkdir()
            (headers / "build-only").write_text("must not enter the UKI")
            (tree / "build").symlink_to(headers)
            (tree / "source").symlink_to(headers)
            image = work / "image"
            image.write_text("kernel image")
            out = work / "out"
            result = subprocess.run(
                [
                    "bash",
                    str(Path(__file__).with_name("materialize-kernel.sh")),
                    str(work / "tree"),
                    "rescue-version",
                    str(image),
                    str(out),
                ],
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            modules = out / "kernel-modules/lib/modules/rescue-version"
            self.assertFalse((modules / "kernel").is_symlink())
            self.assertEqual((modules / "kernel/rescue.ko").read_text(), "runtime module")
            self.assertEqual((modules / "modules.dep").read_text(), "kernel/rescue.ko:\n")
            self.assertFalse((modules / "build").exists())
            self.assertFalse((modules / "source").exists())
            self.assertEqual((out / "kernel").read_text(), "kernel image")


if __name__ == "__main__":
    unittest.main()
