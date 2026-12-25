import hashlib
import io
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import tarfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
GNU_TAR = "GNU tar" in subprocess.run(
    ["tar", "--version"], capture_output=True, text=True
).stdout


class InstallTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "state").mkdir()
        self.volume = self.root / "volume"
        self.volume.write_bytes(b"\0" * 4096)
        self.payload = b"EROFS test payload"
        digest = hashlib.sha256(self.payload).hexdigest()
        (self.root / "layers.tsv").write_text(
            f"nixos\t{self.volume}\t{len(self.payload)}\t{digest}\t4096\n"
        )
        # A regular file substitutes for the zvol; writes and checksum checks are real.
        script = (SCRIPTS / "receive.sh").read_text().replace(
            "[[ -b $volume ]]", "[[ -f $volume ]]"
        )
        self.receiver = self.root / "receive.sh"
        self.receiver.write_text(script)
        tools = self.root / "bin"
        tools.mkdir()
        blockdev = tools / "blockdev"
        blockdev.write_text('#!/usr/bin/env bash\nwc -c < "$2"\n')
        blockdev.chmod(0o755)
        self.env = {
            **os.environ,
            "PATH": f"{tools}:{os.environ['PATH']}",
            "NDH_INSTALL_DIR": str(self.root),
            "TAR_FILENAME": "nixos.erofs",
            "TAR_SIZE": str(len(self.payload)),
        }

    def receive(self, payload=None, **env):
        return subprocess.run(
            ["bash", str(self.receiver)],
            input=self.payload if payload is None else payload,
            env={**self.env, **env},
            capture_output=True,
        )

    def test_stream_is_written_and_verified(self):
        result = self.receive()
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(self.volume.read_bytes()[:len(self.payload)], self.payload)
        self.assertTrue((self.root / "state/nixos.done").exists())

    def test_corrupted_stream_never_marks_layer_complete(self):
        result = self.receive(b"X" * len(self.payload))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"checksum mismatch", result.stderr)
        self.assertFalse((self.root / "state/nixos.done").exists())

    def test_wrong_archive_size_is_rejected_before_writing(self):
        result = self.receive(TAR_SIZE="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"incorrect size", result.stderr)
        self.assertEqual(self.volume.read_bytes(), b"\0" * 4096)

    def test_unexpected_member_is_rejected(self):
        result = self.receive(TAR_FILENAME="../../other")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"unexpected archive member", result.stderr)
        self.assertEqual(self.volume.read_bytes(), b"\0" * 4096)

    def test_duplicate_layer_is_rejected_before_writing(self):
        (self.root / "state/nixos.done").touch()
        result = self.receive()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"duplicate", result.stderr)
        self.assertEqual(self.volume.read_bytes(), b"\0" * 4096)

    def test_confirmation_must_match_disk(self):
        result = subprocess.run(
            ["bash", str(SCRIPTS / "install.sh"),
             "--disk", "/dev/sda", "--confirm", "/dev/sdb"],
            capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"--confirm must repeat", result.stderr)

    def check_install_version(self, expected_system, stage1=False):
        for name in ["manifest.env", "format.sh", "finalize.sh", "registration"]:
            (self.root / name).write_text("fixture\n")
        (self.root / "system-path").write_text("/nix/store/current-system\n")
        if expected_system is not None:
            (self.root / "expected-system").write_text(expected_system + "\n")
        initrd_release = self.root / "initrd-release"
        if stage1:
            initrd_release.touch()
        # Stop before privileged operations; exercise the real version preflight.
        script = (SCRIPTS / "install.sh").read_text().replace(
            "netinstall_system=/etc/ndh/netinstall-system",
            f'netinstall_system="{self.root / "expected-system"}"',
        ).replace("/etc/initrd-release", str(initrd_release)).replace(
            '[[ $EUID == 0 ]] || die "run as root"', "exit 0"
        )
        installer = self.root / "install.sh"
        installer.write_text(script)
        return subprocess.run(
            ["bash", str(installer), "--disk", "/dev/sda", "--confirm", "/dev/sda"],
            capture_output=True,
        )

    def test_matching_install_version_passes_preflight(self):
        result = self.check_install_version("/nix/store/current-system")
        self.assertEqual(result.returncode, 0, result.stderr.decode())

    def test_matching_initrd_install_passes_preflight(self):
        result = self.check_install_version("/nix/store/current-system", stage1=True)
        self.assertEqual(result.returncode, 0, result.stderr.decode())

    def test_wrong_install_version_is_refused(self):
        result = self.check_install_version("/nix/store/another-system")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"does not match this netinstall", result.stderr)

    def test_unpinned_guest_is_refused(self):
        result = self.check_install_version(None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"not a version-pinned netinstall", result.stderr)

    def test_missing_vfat_driver_aborts_before_formatting(self):
        (self.root / "state").rmdir()
        for name in ["receive.sh", "finalize.sh", "registration"]:
            (self.root / name).write_text("fixture\n")
        (self.root / "manifest.env").write_text(f"expected_disk={self.volume.resolve()}\n")
        (self.root / "system-path").write_text("/nix/store/current-system\n")
        (self.root / "expected-system").write_text("/nix/store/current-system\n")
        (self.root / "format.sh").write_text(
            f'touch "{self.root / "formatted"}"\nexit 1\n'
        )
        for name, body in {
            "flock": "exit 0",
            "mountpoint": "exit 1",
            "lsblk": 'if [[ $1 == -dn ]]; then echo disk; fi',
            "zpool": "exit 0",
            "modprobe": 'if [[ $1 == vfat ]]; then echo "vfat unavailable" >&2; exit 1; fi',
        }.items():
            tool = self.root / "bin" / name
            tool.write_text("#!/usr/bin/env bash\n" + body + "\n")
            tool.chmod(0o755)
        script = (SCRIPTS / "install.sh").read_text().replace(
            "netinstall_system=/etc/ndh/netinstall-system",
            f'netinstall_system="{self.root / "expected-system"}"',
        ).replace(
            '[[ $EUID == 0 ]] || die "run as root"', "true"
        ).replace(
            "/run/ndh-netinstall.lock", str(self.root / "install.lock")
        ).replace("[[ -b $disk ]]", "[[ -f $disk ]]")
        installer = self.root / "install.sh"
        installer.write_text(script)
        result = subprocess.run(
            ["bash", str(installer), "--disk", str(self.volume),
             "--confirm", str(self.volume)],
            env=self.env, capture_output=True,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"vfat unavailable", result.stderr)
        self.assertFalse((self.root / "formatted").exists())

    def finalize(self, stage1):
        tools = self.root / "bin"
        for command in ["bash", "cat"]:
            (tools / command).symlink_to(shutil.which(command))
        log = self.root / "commands"
        for command, body in {
            "mount": 'printf "mount %s\\n" "$*" >> "$COMMAND_LOG"',
            "unshare": '''
                [[ $1 == --mount && $2 == --propagation && $3 == private ]] || exit 1
                printf "unshare\\n" >> "$COMMAND_LOG"
                shift 3
                exec "$@"
            ''',
            "nix-store": '''
                printf "nix-store %s\\n" "$*" >> "$COMMAND_LOG"
                cat > "$REGISTRATION_LOG"
            ''',
            "nixos-install": '''
                [[ -z ${NIX_REMOTE:-} ]] || exit 1
                printf "nixos-install %s\\n" "$*" >> "$COMMAND_LOG"
            ''',
        }.items():
            tool = tools / command
            tool.write_text("#!/bin/bash\nset -euo pipefail\n" + body + "\n")
            tool.chmod(0o755)
        registration = self.root / "registration"
        registration.write_text("test closure registration\n")
        script = (SCRIPTS / "finalize.sh").read_text()
        replacements = {
            "@poolName@": "tank",
            "@espLabel@": "test-ESP",
            "@espMountOptions@": "fmask=0077,dmask=0077",
            "@rwMountPoint@": "/nix/.rw-store",
            "@mountLayers@": "",
            "@lowerdir@": "/mnt/nix/.ro-store",
            "@installationTools@": str(self.root),
            "@installSystemPath@": "/nix/store/test-system",
            "@registration@": str(registration),
            "/mnt": str(self.root / "mnt"),
            "[[ -e /etc/initrd-release ]]": "true" if stage1 else "false",
        }
        for old, new in replacements.items():
            script = script.replace(old, new)
        finalizer = self.root / "finalize.sh"
        finalizer.write_text(script)
        env = {
            **self.env,
            "COMMAND_LOG": str(log),
            "REGISTRATION_LOG": str(self.root / "loaded-registration"),
        }
        if stage1:
            env["NIX_REMOTE"] = "daemon"
        result = subprocess.run(["bash", str(finalizer)], env=env, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual((self.root / "loaded-registration").read_text(),
                         registration.read_text())
        self.assertIn(
            "mount -o fmask=0077,dmask=0077 /dev/disk/by-partlabel/test-ESP",
            log.read_text(),
        )
        return log.read_text()

    def test_initrd_finalizes_from_installed_store_in_private_namespace(self):
        log = self.finalize(stage1=True)
        self.assertLess(log.index("unshare\n"), log.index("mount --bind"))
        self.assertLess(log.index("mount --bind"), log.index("nix-store "))
        self.assertLess(log.index("nix-store "), log.index("nixos-install "))
        self.assertIn("--system /nix/store/test-system", log)
        self.assertIn('--substituters  --option build-users-group  --no-channel-copy', log)

    def test_raw_image_finalization_keeps_existing_execution_mode(self):
        log = self.finalize(stage1=False)
        self.assertNotIn("unshare\n", log)
        self.assertNotIn("mount --bind", log)
        self.assertIn("nixos-install ", log)

    def test_other_layer_names_use_the_same_receiver(self):
        manifest = self.root / "layers.tsv"
        manifest.write_text(manifest.read_text().replace("nixos\t", "other-host\t"))
        result = self.receive(TAR_FILENAME="other-host.erofs")
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertTrue((self.root / "state/other-host.done").exists())

    def test_image_larger_than_zvol_capacity_is_refused(self):
        manifest = self.root / "layers.tsv"
        manifest.write_text(manifest.read_text().replace("\t4096\n", "\t1\n"))
        result = self.receive()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"exceeds its zvol capacity", result.stderr)
        self.assertEqual(self.volume.read_bytes(), b"\0" * 4096)

    @unittest.skipUnless(GNU_TAR, "GNU tar is required")
    def test_archive_stream_uses_receiver(self):
        result = self.extract_archive(self.archive())
        self.assertEqual(result.returncode, 0, result.stderr.decode())
        self.assertEqual(self.volume.read_bytes()[:len(self.payload)], self.payload)
        self.assertFalse((self.root / "nixos.erofs").exists())

    @unittest.skipUnless(GNU_TAR, "GNU tar is required")
    def test_truncated_archive_fails(self):
        result = self.extract_archive(self.archive()[:513])
        self.assertNotEqual(result.returncode, 0)

    def archive(self):
        stream = io.BytesIO()
        with tarfile.open(fileobj=stream, mode="w") as archive:
            member = tarfile.TarInfo("nixos.erofs")
            member.size = len(self.payload)
            archive.addfile(member, io.BytesIO(self.payload))
        return stream.getvalue()

    def extract_archive(self, archive):
        return subprocess.run(
            ["tar", "--extract", "--file=-",
             '--to-command=bash "$NDH_INSTALL_DIR/receive.sh"'],
            input=archive, env=self.env, cwd=self.root, capture_output=True,
        )


if __name__ == "__main__":
    unittest.main()
