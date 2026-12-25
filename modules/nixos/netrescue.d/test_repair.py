import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import unittest


TOOLS = r"""
import fcntl, json, os, sys
from pathlib import Path
tool = Path(sys.argv[0]).name
args = sys.argv[1:]
root = Path(os.environ["TEST_WORK"])
state = json.loads((root / "state.json").read_text())
with (root / "commands.jsonl").open("a") as log:
    log.write(json.dumps([tool, *args]) + "\n")
def save():
    (root / "state.json").write_text(json.dumps(state))
if tool == "id":
    print(0)
elif tool == "flock":
    if int(os.environ.get("LOCK_BUSY", "0")):
        sys.exit(1)
    fcntl.flock(int(args[-1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
elif tool == "mountpoint":
    sys.exit(0 if args[-1] in state["mounts"] else 1)
elif tool == "findmnt":
    column = args[args.index("-o") + 1]
    if "-M" in args:
        target = args[args.index("-M") + 1]
        if target not in state["mounts"]:
            sys.exit(1)
        source = state["mounts"][target]
        print(source if column == "SOURCE" else state.get("types", {}).get(target, "zfs" if source.startswith(("tank/", "other-pool/")) else "tmpfs"))
    else:
        print("\n".join(state["mounts"] if column == "TARGET" else state["mounts"].values()))
elif tool == "mount":
    if "-t" in args and args[args.index("-t") + 1] == "overlay":
        if os.environ.get("FAIL_OVERLAY"):
            print("overlay mount failed", file=sys.stderr)
            sys.exit(32)
    target = args[-1]
    state["mounts"][target] = state["mounts"].get(args[-2], args[-2]) if "--bind" in args else args[-2]
    save()
elif tool == "umount":
    if os.environ.get("FAIL_UMOUNT"):
        print("target is busy", file=sys.stderr)
        sys.exit(32)
    target = args[-1]
    state["mounts"] = {k: v for k, v in state["mounts"].items() if k != target and not k.startswith(target + "/")}
    save()
elif tool == "zpool":
    print(os.environ.get("POOL_READONLY", "off"))
elif tool == "zfs":
    if args[0] == "list":
        print("\n".join(state["snapshots"]))
    elif args[0] == "destroy":
        if args[1] == os.environ.get("FAIL_DESTROY"):
            print("snapshot is busy", file=sys.stderr)
            sys.exit(1)
        state["snapshots"].remove(args[1])
        save()
elif tool == "unshare":
    command = args[args.index("--") + 1:]
    os.execv(command[0], command)
elif tool == "nixos-enter":
    sys.exit(int(os.environ.get("ENTER_EXIT", "0")))
elif tool == "chroot":
    (root / "registration").write_text(sys.stdin.read())
"""


class RepairFixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(self.tmp.cleanup)
        self.work = Path(self.tmp.name)
        self.rescue = self.work / "rescue"
        (self.rescue / "booted-system").mkdir(parents=True)
        self.target = self.work / "mnt"
        self.resolve = self.work / "resolve"
        self.resolve.mkdir()
        sock = socket.socket(socket.AF_UNIX)
        sock.bind(str(self.resolve / "io.systemd.Resolve"))
        sock.close()
        self.current_id = "0123456789abcdef0123456789abcdef"
        self.old_id = "fedcba9876543210fedcba9876543210"
        (self.work / "boot-id").write_text("01234567-89ab-cdef-0123-456789abcdef\n")
        self.old_snapshots = [
            f"tank/{dataset}@ndh-netrescue-{self.old_id}"
            for dataset in ("root", "nix", "home")
        ]
        self.state = {
            "mounts": {
                "/": "overlay",
                **{
                    str(self.rescue / "datasets" / dataset): f"tank/{dataset}"
                    for dataset in ("root", "nix", "home", "boot")
                },
            },
            "snapshots": self.old_snapshots + ["tank/nix@keep-this-backup"],
        }
        self.save()
        self.bin = self.work / "bin"
        self.bin.mkdir()
        mock = self.bin / "mock"
        mock.write_text(f"#!{sys.executable}\n{TOOLS}")
        mock.chmod(0o755)
        for tool in (
            "id", "flock", "mountpoint", "findmnt", "mount", "umount",
            "zpool", "zfs", "unshare", "nixos-enter", "chroot",
        ):
            (self.bin / tool).symlink_to(mock.name)
        self.script = self.work / "netrescue-repair"
        script = Path(__file__).with_name("repair.sh").read_text()
        replacements = {
            "bash": shutil.which("bash").lstrip("/"),
            "runtimePath": str(self.bin),
            "rescueRoot": str(self.rescue),
            "targetRoot": str(self.target),
            "poolName": "tank",
            "snapshotPrefix": "ndh-netrescue-",
            "bootIdFile": str(self.work / "boot-id"),
            "resolveRuntime": str(self.resolve),
            "storeMountPoint": "/nix/store",
            "rwMountPoint": "/nix/.rw-store",
            "mountLayers": "\n".join(
                f'mkdir -p "$targetRoot/nix/.ro-store.{layer}"\n'
                f'mount -o bind,ro "/nix/.ro-store.{layer}" "$targetRoot/nix/.ro-store.{layer}"'
                for layer in ("host", "imac", "nixos")
            ),
            "lowerdir": ":".join(
                f"$targetRoot/nix/.ro-store.{layer}" for layer in ("host", "imac", "nixos")
            ),
        }
        for name, value in replacements.items():
            script = script.replace(f"@{name}@", value)
        self.script.write_text(script)
        self.script.chmod(0o755)
        self.env = {
            **os.environ,
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "TEST_WORK": str(self.work),
        }

    def save(self):
        (self.work / "state.json").write_text(json.dumps(self.state))

    def run_repair(self, *args, **env):
        return subprocess.run(
            ["bash", str(self.script), *args],
            env={**self.env, **env},
            capture_output=True,
            text=True,
        )

    def commands(self, tool):
        path = self.work / "commands.jsonl"
        commands = [json.loads(line) for line in path.read_text().splitlines()]
        return [command[1:] for command in commands if command[0] == tool]


class RepairTests(RepairFixture):
    def test_mounts_persistent_store_and_private_dns_runtime(self):
        result = self.run_repair("mount")
        self.assertEqual(result.returncode, 0, result.stderr)
        mounts = self.commands("mount")
        overlay = next(args for args in mounts if "overlay" in args)
        options = overlay[overlay.index("-o") + 1]
        self.assertIn(f"upperdir={self.target}/nix/.rw-store/upper", options)
        self.assertIn(f"workdir={self.target}/nix/.rw-store/work", options)
        self.assertIn(
            ":".join(f"{self.target}/nix/.ro-store.{layer}" for layer in ("host", "imac", "nixos")),
            options,
        )
        self.assertNotIn(".ro-store.installed", options)
        self.assertTrue(all(args[-1] != "/nix/store" for args in mounts))
        self.assertIn(["-o", "bind,ro", str(self.resolve), str(self.target / "run/systemd/resolve")], mounts)
        self.assertEqual(self.commands("umount"), [])

    def test_enter_is_private_and_unmounts_after_return_or_failure(self):
        for status in ("0", "7"):
            with self.subTest(status=status):
                result = self.run_repair("enter", ENTER_EXIT=status)
                self.assertEqual(result.returncode, int(status), result.stderr)
                self.assertIn("--propagation", self.commands("unshare")[-1])
                self.assertIn("private", self.commands("unshare")[-1])
                self.assertIn("NIX_REMOTE=local", self.commands("nixos-enter")[-1][-1])
                self.assertNotIn(str(self.target), json.loads((self.work / "state.json").read_text())["mounts"])

    def test_failed_mount_rolls_back_without_claiming_success(self):
        result = self.run_repair("mount", FAIL_OVERLAY="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("overlay mount failed", result.stderr)
        self.assertNotIn("Mounted the persistent installation", result.stderr)
        self.assertEqual(self.commands("umount"), [["-R", str(self.target)]])

    def test_busy_rollback_is_reported_and_can_be_retried(self):
        result = self.run_repair("mount", FAIL_OVERLAY="1", FAIL_UMOUNT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Automatic unmount failed", result.stderr)
        result = self.run_repair("unmount")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_refuses_existing_unrelated_mount_without_unmounting_it(self):
        self.state["mounts"][str(self.target)] = "other-pool/root"
        self.save()
        for action in ("mount", "unmount"):
            with self.subTest(action=action):
                result = self.run_repair(action)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.commands("umount"), [])

    def test_refuses_non_zfs_mount_with_a_matching_source_name(self):
        self.state["mounts"][str(self.target)] = "tank/root"
        self.state["types"] = {str(self.target): "tmpfs"}
        self.save()
        result = self.run_repair("unmount")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not a ZFS installation", result.stderr)
        self.assertEqual(self.commands("umount"), [])

    def test_missing_dns_fails_before_mounting_the_installation(self):
        (self.resolve / "io.systemd.Resolve").unlink()
        result = self.run_repair("mount")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("resolver is unavailable", result.stderr)
        self.assertEqual(self.commands("mount"), [])

    def test_concurrent_repair_operation_is_rejected_before_mounts(self):
        result = self.run_repair("mount", LOCK_BUSY="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Another repair operation is running", result.stderr)
        self.assertEqual(self.commands("mount"), [])

    def test_rejects_invalid_or_current_snapshot_ids(self):
        for boot_id in ("bad", "../unsafe", self.current_id):
            with self.subTest(boot_id=boot_id):
                result = self.run_repair("cleanup-snapshots", boot_id)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.commands("zfs"), [])

    def test_mounted_snapshot_bind_blocks_all_destruction(self):
        self.state["mounts"]["/mounted-old-upper"] = self.old_snapshots[1] + "[/.rw-store/upper]"
        self.save()
        result = self.run_repair("cleanup-snapshots", self.old_id)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no snapshots were removed", result.stderr)
        self.assertEqual(self.commands("zfs"), [])

    def test_cleanup_is_scoped_and_retryable_after_partial_failure(self):
        result = self.run_repair("cleanup-snapshots", self.old_id, FAIL_DESTROY=self.old_snapshots[1])
        self.assertNotEqual(result.returncode, 0)
        result = self.run_repair("cleanup-snapshots", self.old_id)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("already absent", result.stderr)
        self.assertEqual(json.loads((self.work / "state.json").read_text())["snapshots"], ["tank/nix@keep-this-backup"])


class RetainRepairTests(RepairFixture):
    def test_retains_and_registers_closure_without_overwriting_existing_store_paths(self):
        source = self.work / "initrd-store"
        source.mkdir()
        package = source / ("0" * 32 + "-repair")
        (package / "bin").mkdir(parents=True)
        (package / "bin/netrescue-repair").write_text("#!/bin/sh\n")
        (package / "bin/netrescue-repair").chmod(0o755)
        dependency = source / ("1" * 32 + "-dependency")
        dependency.mkdir()
        (dependency / "data").write_text("initrd dependency")
        root = self.work / "sysroot"
        target_store = root / str(source).lstrip("/")
        target_store.mkdir(parents=True)
        existing = target_store / dependency.name
        existing.mkdir()
        (existing / "data").write_text("installed dependency")
        closure = self.work / "closure"
        closure.mkdir()
        (closure / "store-paths").write_text(f"{package}\n{dependency}\n")
        (closure / "registration").write_text("fixture registration\n")
        script = Path(__file__).with_name("retain-repair.sh").read_text()
        script = script.replace("/sysroot", str(root)).replace("/nix/store", str(source))
        retained = self.work / "retain-repair.sh"
        retained.write_text(script)
        result = subprocess.run(
            ["bash", str(retained), str(closure), str(package)],
            env=self.env,
            capture_output=True,
            text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        shutil.rmtree(source)
        self.assertTrue((target_store / package.name / "bin/netrescue-repair").exists())
        self.assertEqual((existing / "data").read_text(), "installed dependency")
        self.assertEqual((self.work / "registration").read_text(), "fixture registration\n")
        self.assertIn("--store", self.commands("chroot")[0])
        self.assertIn("local", self.commands("chroot")[0])
        self.assertEqual(os.readlink(root / "run/ndh-netrescue/bin/netrescue-repair"), f"{package}/bin/netrescue-repair")
        self.assertEqual(os.readlink(root / "nix/var/nix/gcroots/ndh-netrescue-repair"), str(package))


if __name__ == "__main__":
    unittest.main()
