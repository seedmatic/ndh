{
  self,
  worktreePath,
  lib,
  catalog,
  config,
  pkgs,
  ndh,
  ...
}:
let
  nixDaemonTmpDir = "/private/var/nix-daemon.tmp";
  user = config.profile.user;
  userName = user.name;
  userDescription = user.description;
  userHome = user.home;
  userShell = user.shell;
  cacheCatalog = catalog.caches;
in
{
  imports = [
    ./networking.nix
  ];

  # Enable automatic backup of conflicting files during activation
  environment.etc.backup.enable = true;

  # One CA bundle for both user and daemon contexts: security.pki's, which is the public
  # cacert set PLUS the fleet's tls-authority roots. The plain cacert bundle these paths
  # used to carry left every SSL_CERT_FILE reader (nix, git, curl, Go) unable to verify a
  # leaf of our own authority.
  environment.etc."ssl/certs/ca-bundle.crt".source =
    config.environment.etc."ssl/certs/ca-certificates.crt".source;
  environment.etc."ssl/cert.pem".source =
    config.environment.etc."ssl/certs/ca-certificates.crt".source;
  environment.etc."gitconfig".text = ''
    [http]
      sslVerify = true
      sslCAInfo = /etc/ssl/cert.pem
  '';

  # Add darwin-rebuild to system packages for easy rebuilds
  environment.systemPackages = [
    self.inputs.darwin.packages.${pkgs.stdenv.hostPlatform.system}.darwin-rebuild
    self.inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system}.omo-ai
  ];

  # Export a canonical CA path for CLI tooling (including sudo -H flows)
  # to avoid OpenSSL/libcurl/git trust-store drift on Darwin.
  environment.variables = {
    SSL_CERT_FILE = "/etc/ssl/cert.pem";
    NIX_SSL_CERT_FILE = "/etc/ssl/cert.pem";
    GIT_SSL_CAINFO = "/etc/ssl/cert.pem";
    CURL_CA_BUNDLE = "/etc/ssl/cert.pem";
  };

  # Preserve TLS/CA environment variables through sudo so privileged nix/git
  # commands don't require repeating `sudo env ...` on Darwin.
  security.sudo.extraConfig = ''
    Defaults env_keep += "SSL_CERT_FILE NIX_SSL_CERT_FILE GIT_SSL_CAINFO CURL_CA_BUNDLE"
  '';

  # Belt-and-suspenders: ensure canonical Nix paths are on PATH for login shells
  # so darwin-rebuild and privileged tools are discoverable.
  environment.shellInit = lib.mkAfter ''
    prepend_path() {
      case ":$PATH:" in
        *":$1:"*) ;; # already present
        *) PATH="$1:$PATH" ;;
      esac
    }

    if [ -d /run/current-system/sw/bin ]; then
      # Order matters: wrappers (when present), then current-system, then default profile
      prepend_path /nix/var/nix/profiles/default/bin
      prepend_path /run/current-system/sw/bin
      if [ -d /run/wrappers/bin ]; then
        prepend_path /run/wrappers/bin
      fi
      export PATH
    fi
  '';

  # Create symlink to host-specific flake for darwin-rebuild without --flake
  # Point to the exact nix-darwin-home source used for this activation (store path),
  # so /etc/nix-darwin stays reproducible and does not depend on mutable git state.
  #
  # ⚠️ THE CONSEQUENCE: because this pins `self.outPath` — a FROZEN STORE COPY of the
  # tree that was activated — a bare `darwin-rebuild switch` rebuilds THAT copy and is
  # therefore a NO-OP with respect to your working tree. Editing a module and
  # re-activating changes nothing, and the failure is silent: activation reports
  # success and the generation number advances while the configuration is identical.
  #
  # To pick up an edit you must name the tree:
  #
  #     darwin-rebuild --flake /path/to/ndh#<host> switch
  #
  # which also RE-PINS this wrapper to the new copy, so subsequent bare switches
  # track that one instead. (`flake.nix~local` keeps the previous pin as a rollback
  # breadcrumb; it is GC-able, so do not rely on it.)
  #
  # This is NOT, however, an explanation for "my change did not take effect" on its
  # own — on 2026-09-27 that symptom came from a CORRUPTED STORE PATH instead (see
  # modules/.common.d/bootstrap-linux-builder.d), where the evaluation was correct and
  # the bytes on disk were not. Check `nix-store --verify-path` on the file you are
  # reading before blaming this pin.
  #
  # Use hostAlias if available (e.g., "nikopol"), otherwise fall back to hostName
  environment.etc."nix-darwin/flake.nix".source =
    let
      hostDir =
        if
          config.profile.host ? hostAlias
          && config.profile.host.hostAlias != null
          && config.profile.host.hostAlias != ""
        then
          config.profile.host.hostAlias
        else
          config.networking.hostName;
      # Create a flake wrapper that references the activated nix-darwin-home source
      flakeContent = ''
        {
          description = "nix-darwin configuration for ${hostDir}";
          inputs.nix-darwin-home.url = "path:${self.outPath}?dir=hosts/${hostDir}";
          outputs = { nix-darwin-home, ... }: nix-darwin-home.outputs;
        }
      '';
    in
    ndh.store.writeText "flake.nix" flakeContent;

  # nix-darwin's weekly GC daemon logs nowhere: it exited 1 on both Macs on 2026-10-18 and left no trace of why.
  launchd.daemons.nix-gc.serviceConfig = lib.mkIf config.nix.gc.automatic {
    StandardOutPath = "/var/log/nix-gc.log";
    StandardErrorPath = "/var/log/nix-gc.log";
  };

  # Every launchd daemon's log under /var/log rotates weekly, 4 kept, compressed. The list is derived from the
  # daemons, so a new one cannot be forgotten, and each file keeps its daemon's owner, so a daemon that is not
  # root can still write it after a rotation. N: no process to signal (newsyslog would signal syslogd). None
  # of them is KeepAlive today; a long-running daemon would keep writing into the renamed file until it restarts.
  environment.etc."newsyslog.d/ndh.conf".text =
    let
      logs = lib.concatMap (
        d:
        let
          sc = d.serviceConfig;
          # nix-darwin's serviceConfig carries these options null by default: `or` does not cover null.
          orDefault = v: d: if v == null then d else v;
          owner = "${orDefault (sc.UserName or null) "root"}:${orDefault (sc.GroupName or null) "wheel"}";
        in
        map (path: { inherit path owner; }) (
          lib.unique (
            lib.filter (p: p != null && lib.hasPrefix "/var/log/" p) [
              (sc.StandardOutPath or null)
              (sc.StandardErrorPath or null)
            ]
          )
        )
      ) (lib.attrValues config.launchd.daemons);
      byPath = lib.attrValues (lib.listToAttrs (map (l: lib.nameValuePair l.path l) logs));
    in
    "# logfilename\t[owner:group]\tmode\tcount\tsize\twhen\tflags\n"
    + lib.concatMapStrings (l: "${l.path}\t${l.owner}\t644\t4\t*\t$W0D0\tZN\n") byPath;

  # auto manage nixbld users with nix darwin
  nix = {

    settings.sandbox = false;

    # No `include`: a file outside ndh, read after these settings, overrode them at the daemon's next start.
    # /etc/nix/flox.conf, the flox installer's, did (max-jobs = auto, a trust key the catalog does not
    # hold); what it set that we keep is declared in settings below.
    # No accept-flake-config: with it, a trusted user took any flake's nixConfig (substituters, keys) silently.
    extraOptions = ''
      !include /run/ndh/ndh-attic-substituters.conf
      always-allow-substitutes = true
      min-free = ${toString (10 * 1024 * 1024 * 1024)}  # 10 GB
      max-free = ${toString (20 * 1024 * 1024 * 1024)}  # 20 GB
      ssl-cert-file = /etc/ssl/cert.pem
      # experimental-features declared in modules/.common.d/nix-settings.nix
      # (baseline for both NixOS and nix-darwin).
      extra-platforms = aarch64-darwin
      # Add binary caches for substitution
      extra-trusted-substituters = ${cacheCatalog.flox.substituter} ${cacheCatalog."flox-hub".substituter}
      extra-trusted-public-keys = ${cacheCatalog.nixos.publicKey} ${cacheCatalog.flox.publicKey} ${
        cacheCatalog."flox-hub".publicKey
      }
      # Increase download buffer size to prevent buffer full warnings
      download-buffer-size = 268435456  # 256 MB (was 64 MB default)
      # No `extra-substituters` here: modules/.common.d/cache-trust.nix is its SINGLE owner and
      # already emits every catalog entry that carries one (nixos, flox, aseippFastly).
      # This line used to restate three of them, so nix.conf carried two `extra-substituters`
      # declarations — and the restatement is what let a regional mirror stay active long after it
      # stopped being wanted. One owner, derived from the catalog.
    '';

    # Configure NIX_PATH for legacy nix commands and <nixpkgs> imports
    nixPath = [
      "nixpkgs=${pkgs.path}"
      "darwin=${self.inputs.darwin}"
      "home-manager=${self.inputs.home-manager}"
    ];

    # Optimize the store
    # Disable automatic optimise for faster iterative builds; run `nix-store --optimise` manually when idle.
    optimise.automatic = false; # (@codebase) Was true. Manual optimise recommended.

    settings = {

      # Ensure SSL Cert file path located correctly
      ssl-cert-file = "/etc/ssl/cert.pem";

      # Kept from flox.conf: fail a substitution quickly on Fastly's lossy routes, and let the caller retry.
      connect-timeout = 10;
      stalled-download-timeout = 30;

      # Sandbox disabled: llm-agents.nix packages (omo-ai, ...) need
      # __noChroot (e.g. builds write to /tmp during build), which a
      # strict sandbox rejects. Re-enable (`sandbox = true`) once those packages
      # no longer require it.
      # sandbox = false;  # moved to nix.settings.sandbox above
      # A COPY of nix 2.34.8's darwin default (src/libstore/globals.cc) WITHOUT /private/tmp and
      # /private/var/tmp: the profile opens every sandbox path, so those two let a build read whatever
      # any user leaves there. With the daemon's own TMPDIR below, a sandboxed build no longer sees
      # /private/tmp (measured 2026-10-13: a 0644 file of another user there turns unreadable, and
      # every darwin host build still builds). A nix bump that adds a default path loses it here: re-check
      # globals.cc and re-run the darwin sandbox probe at every nix bump.
      sandbox-paths = [
        "/System/Library/Frameworks"
        "/System/Library/PrivateFrameworks"
        "/bin/sh"
        "/bin/bash"
        "/usr/lib"
      ];

    };

    # The other door to /private/tmp: Nix's darwin profile also opens `(subpath _GLOBAL_TMP_DIR)`, the
    # DAEMON's TMPDIR — /private/tmp when unset, where any user or installer drops files. The
    # builds' own directories live under build-dir (/nix/var/nix/builds), so this dir only holds the
    # root daemon's temp files: 0700 root, never a shared /tmp.
    envVars.TMPDIR = nixDaemonTmpDir;
  };
  # Before the daemon is reloaded with the TMPDIR above: it must exist, owned by root and closed to
  # everyone else, on every activation (a mode someone loosened is put back).
  system.activationScripts.preActivation.text = ''
    mkdir -p ${nixDaemonTmpDir}
    chown root:wheel ${nixDaemonTmpDir}
    chmod 0700 ${nixDaemonTmpDir}
  '';

  nixpkgs.config = import (worktreePath.of "modules/.common.d/nixpkgs-config.nix");

  nixpkgs.overlays = (config.nixpkgs.overlays or [ ]) ++ [
    (final: prev: {
      # Force tailscale to skip checks at the nixpkgs layer so builds never run tests
      tailscale = prev.tailscale.overrideAttrs (old: {
        doCheck = false;
        dontCheck = true;
        checkPhase = "echo skipping tailscale checkPhase";
        installCheckPhase = "echo skipping tailscale installCheckPhase";
        phases = builtins.filter (p: p != "checkPhase") (old.phases or [ ]);
      });
    })
  ];

  # Disable Google update services that trigger notifications
  services.disable-google-updaters.enable = true;

  # Disable Spotlight indexing and clean stale indexes on mounted volumes
  services.disable-spotlight.enable = true;

  # Disable optional third-party background agents (Duet, Microsoft AutoUpdate)
  services.disable-unwanted-agents.enable = true;

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 5;

  system.primaryUser = userName;

  users.users.${userName} = {
    home = userHome;
    description = userDescription;
    shell = userShell;
    uid = pkgs.lib.mkIf (user.uid != null) user.uid;
    # Primary group name already userName; set gid on group definition below
  };
  users.groups.${userName} = pkgs.lib.mkIf (user.gid != null) { gid = user.gid; };

}
