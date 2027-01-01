{ tailscale-fork, ... }:
final: prev:
let
  # Source tree of the fork (consumed as a flake input). We build
  # tailscale ourselves from this source with nixpkgs' stock Go
  # toolchain (`prev.buildGo127Module` -> `prev.go_1_27`), which is
  # already substitutable from cache.nixos.org. The fork's own flake
  # would instead override `go_1_27` with `tailscale/go` (a custom Go
  # built from source), which forces a Go rebuild under qemu binfmt on
  # aarch64 builders and crashes (`lfstack.push invalid packing`).
  forkSrc = tailscale-fork;

  flakeHashes = builtins.fromJSON (builtins.readFile "${forkSrc}/flakehashes.json");

  # The fork's flake builds with `name = "tailscale"; pname = "tailscale";`
  # but no `version` attribute, so the upstream version (which headscale's
  # client/server skew check matches against) has to be read out of
  # `VERSION.txt` in the source tree.
  forkVersion =
    let
      raw = builtins.readFile "${forkSrc}/VERSION.txt";
    in
    builtins.replaceStrings [ "\n" ] [ "" ] raw;

  forkShortRev =
    if forkSrc ? shortRev then
      forkSrc.shortRev
    else if forkSrc ? rev then
      builtins.substring 0 7 forkSrc.rev
    else
      "unknown";

  forkBranchTag = "nxmatic-integration";

  tailscaleRev = if forkSrc ? rev then forkSrc.rev else "";

  vendorHash = flakeHashes.vendor.sri;
in
{
  # Rebuilt faithfully from the fork's own `flake.nix` definition
  # (`packages.<system>.tailscale`), but using nixpkgs' stock Go
  # toolchain. Version stamping is layered on top (see ldflags).
  tailscale = prev.buildGo127Module {
    name = "tailscale";
    pname = "tailscale";
    version = forkVersion;
    src = forkSrc;
    vendorHash = vendorHash;
    nativeBuildInputs = [
      prev.makeWrapper
      prev.installShellFiles
    ];
    ldflags = [
      "-X tailscale.com/version.gitCommitStamp=${tailscaleRev}"
    ]
    ++ [
      "-X tailscale.com/version.longStamp=${forkVersion}-${forkBranchTag}-${forkShortRev}"
      "-X tailscale.com/version.shortStamp=${forkVersion}"
      "-X tailscale.com/version.extraGitCommitStamp=${forkShortRev}"
    ];
    env.CGO_ENABLED = 0;
    subPackages = [
      "cmd/tailscale"
      "cmd/tailscaled"
      "cmd/tsidp"
    ];
    doCheck = false;

    # NOTE: We strip the ${PORT} and $FLAGS because they are unset in the
    # environment and cause issues (specifically the unset PORT). At some
    # point, there should be a NixOS module that allows configuration of these
    # things, but for now, we hardcode the default of port 41641 (taken from
    # ./cmd/tailscaled/tailscaled.defaults).
    postInstall =
      prev.lib.optionalString prev.stdenv.isLinux ''
        wrapProgram $out/bin/tailscaled --prefix PATH : ${
          prev.lib.makeBinPath [
            prev.iproute2
            prev.iptables
            prev.getent
            prev.shadow
          ]
        }
        wrapProgram $out/bin/tailscale --suffix PATH : ${prev.lib.makeBinPath [ prev.procps ]}

        sed -i \
          -e "s#/usr/sbin#$out/bin#" \
          -e "/^EnvironmentFile/d" \
          -e 's/''${PORT}/41641/' \
          -e 's/$FLAGS//' \
          ./cmd/tailscaled/tailscaled.service

        install -D -m0444 -t $out/lib/systemd/system ./cmd/tailscaled/tailscaled.service
      ''
      + prev.lib.optionalString (prev.stdenv.buildPlatform.canExecute prev.stdenv.hostPlatform) ''
        installShellCompletion --cmd tailscale \
          --bash <($out/bin/tailscale completion bash) \
          --fish <($out/bin/tailscale completion fish) \
          --zsh <($out/bin/tailscale completion zsh)
      '';
  };
}
