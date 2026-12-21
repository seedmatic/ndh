# Prompt: get an EFI Shell embedded in the OVMF firmware (ndh.d)

## Goal

Produce an OVMF (x86_64) build whose NVRAM template contains `Shell.efi`
and boots into the EFI Shell even with no disk attached, so that qemu can be
used to reproduce/debug the kiwi EFI-shell boot path without needing a rescue
disk image.

## Context

- Repo: ndh.d, worktree `develop/`. Docs: `develop/docs/efi-bootloading.adoc`.
- Current firmware: `pkgs.OVMF` (nixpkgs) with `msVarsTemplate = false` → no
  embedded shell → black screen + cursor with no disk.
- The nixpkgs `OVMF` derivation supports `msVarsTemplate = true`, which runs
  `edk2-vars-generator.py --shell .../Shell.efi` and enrolls the shell as a
  default boot entry in the vars template. Requires `fdSize4MB = true`.
- Build target must be `x86_64-linux` (the guest arch), not the host
  (`aarch64-darwin`). Cross-building from darwin is slow; prefer a linux
  builder or `nixos-rebuild` on a linux host.
- The host already has a linux builder available via
  `bootstrap-linux-builder` (see apps.nix) if needed.

## Task

1. Build OVMF with the embedded shell:
   ```
   # on a linux builder / x86_64-linux host:
   nix build --system x86_64-linux \
     '(import <nixpkgs> { system = "x86_64-linux"; config.allowBroken = true; }).OVMF.override { msVarsTemplate = true; fdSize4MB = true; }'
   ```
   Or, via the repo's package set, add a variant:
   ```
   pkgs.OVMF.override { msVarsTemplate = true; fdSize4MB = true; }
   ```
   in `develop/pkgs/` (e.g. `qemu-efi-shell-firmware.d`) so it is reproducible.

2. Expose it as an app or a documented path so operators can fetch
   `QEMU_EFI.fd` + `QEMU_VARS.ms.fd` (the ms vars contain the shell entry).

3. Verify in qemu:
   ```
   OVMF=<built-fd-dir>/FV
   vars=$(mktemp -t kiwi-shell-vars.XXXXXX.fd)
   cp "$OVMF/QEMU_VARS.ms.fd" "$vars"; chmod 644 "$vars"
   qemu-system-x86_64 -machine q35,accel=tcg -cpu qemu64 -m 512 -smp 2 \
     -drive if=pflash,format=raw,readonly=on,file="$OVMF/QEMU_EFI.fd" \
     -drive if=pflash,format=raw,file="$vars" \
     -vga std -display cocoa -serial unix:/tmp/kiwi-serial.sock,server,nowait
   socat -,raw,echo=0 UNIX-CONNECT:/tmp/kiwi-serial.sock
   ```
   Expected: OVMF boots straight into the EFI Shell prompt (no disk needed).

4. Document the new variant in `develop/docs/efi-bootloading.adoc` and in
   `qemu-host.nix.nix` comments.

## Constraints

- Do not mix architectures: x86 code with x86 vars only.
- Do not use `AAVMF_*` (ARM, 64 MiB) with x86 qemu.
- Combined pflash size must stay <= 8 MiB (QEMU_EFI 4 MiB + QEMU_VARS 4 MiB
  with fdSize4MB is exactly 8 MiB — at the limit; verify qemu accepts it).
- Keep the stock firmware path working for qemu-host (do not break existing
  operators); add the shell variant as an opt-in.

## Deliverables

- A reproducible nix expression / package for OVMF with embedded shell.
- Updated operator docs (command + expected output).
- A short note in `docs/efi-bootloading.adoc` explaining why the base
  firmware has no shell and when to use the shell variant vs. a rescue disk.
