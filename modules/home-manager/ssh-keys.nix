{
  config,
  osConfig ? { },
  pkgs,
  lib,
  worktreePath,
  self,
  ...
}:

let
  ndhCommon = (worktreePath.of "modules/.common.d");
  profile = config._module.specialArgs.profile;
  specialArgs = config._module.specialArgs;
  ndh = config._module.specialArgs.ndh;
  ndhContext = if ndh ? context then ndh.context else null;
  nixBashTrampoline =
    if ndhContext != null && ndhContext ? nixBashTrampoline then
      "${ndhContext.nixBashTrampoline}"
    else
      "${worktreePath.runtimeFile "modules/.common.d/shell.d/nix-bash-trampoline.sh"}";
  userProfile = profile.user;
  userName = profile.user.name; # Use profile user name for tagging
  sshPaths = config.sshPaths;
  loggerTagExtract = "home-manager.activationScripts.${userName}.extractSSHKeys";
  loggerTagAuthorized = "home-manager.activationScripts.${userName}.ensureAuthorizedKeys";
  perUserKeysDir = sshPaths.secretsKeysDir;
  systemManagedSshKeysPipeline =
    pkgs.stdenv.hostPlatform.isLinux || pkgs.stdenv.hostPlatform.isDarwin;
  # HM is user-scope by construction → consume the `user.yaml` slice of
  # the enrichment split regardless of what other profiles the host
  # participates in. The enrichment service (modules/darwin/ssh-keys-
  # enrichment.nix + modules/nixos/systemd/ssh-keys-enrichment.nix)
  # emits this path when profile.names includes "user".
  systemSplitProfileKeysYamlPath = "/run/ndh/ssh-keys.d/profiles/user.yaml";
  # Effective YAML path consumed by ssh-add-keys/launchd.
  effectiveSSHKeysYamlPath = "${perUserKeysDir}.yaml";

  # Externalized KnownHostsCommand script sourced from repo (templated with keysDir)
  #
  # ⛔ caDir is secretsKeysDir, NOT a separate authority directory. It pointed at
  # `<secretsKeysDir>/.authority.d` and that directory can never exist: the
  # extractor wipes secretsKeysDir wholesale (`rm -fr "$userOutputDir"`) on every
  # run, and .authority.d sat inside it. So KnownHostsCommand globbed an absent
  # path and emitted NOTHING — measured on all four hosts, with 0 @cert-authority
  # lines in the operator's known_hosts and 5 raw host keys instead.
  #
  # The consequence was not cosmetic: host verification fell back to pinned raw
  # keys, so the certificate chain only worked in the client→server direction
  # (sshd reading trusted-user-ca.pub) and not the other way. A host-key rotation
  # would therefore have produced "Host key verification failed" on every client.
  #
  # The `-ca.pub` suffix is what scopes the glob; a separate directory added
  # nothing the suffix did not already give.
  knownHostsScript = ndh.store.runCommand "ssh-ca-known-hosts" { } ''
    cp ${
      pkgs.replaceVars ./ssh.d/scripts/ca-known-hosts-command.sh {
        nixBashTrampoline = nixBashTrampoline;
        caDir = perUserKeysDir;
        hostNames = lib.concatStringsSep "," self.fleetHostNames;
      }
    } "$out"
    chmod +x "$out"
  '';

in
{
  assertions = [
    {
      assertion = systemManagedSshKeysPipeline;
      message = ''
        ssh-keys system pipeline requires Linux or Darwin platform.
        This module now expects system-generated split profile YAML as canonical input.
      '';
    }
  ];

  imports = [
    ./ssh-add-keys.nix
    (worktreePath.of "modules/.common.d/ssh-paths.nix")
  ];

  ssh-add-keys = {
    enable = true;
    keyFile = effectiveSSHKeysYamlPath;
    allowedKeyNames = [
      sshPaths.keyName
      "linux-builder"
    ];
  };

  home.file.".ssh" = {
    source = pkgs.lib.mkForce (
      pkgs.lib.cleanSourceWith {
        src = ./ssh.d;
        # Exclude dynamically generated or unwanted files from deployment into ~/.ssh
        # We skip:
        #  - keys.yaml (it is generated separately as yamlHostKeys)
        #  - .gitattributes (repo hygiene only, not needed in target)
        #  - authorized_keys (we will manage / append dynamically at runtime)
        filter =
          path: type:
          let
            base = builtins.baseNameOf path;
          in
          !(
            base == "keys.yaml"
            || base == ".gitattributes"
            || base == "authorized_keys"
            # Rendered below from sshPaths (single source) via replaceVars —
            # excluded here so the templated copy wins over the raw @sshKeysDir@ file.
            || lib.hasSuffix "config.d/host-identity.conf" path
            || lib.hasSuffix "config.d/zones.d/github.conf" path
          );
      }
    );
    recursive = true;
  };

  # The ~/.ssh consumers that embed the SSH key directory: render them from
  # sshPaths (the single source) via replaceVars rather than committing the
  # literal path, so a future sshPaths move can't strand them (as it did when the
  # dir went ~/.local/var/run/secrets/ssh-keys → ~/.local/share/ndh/ssh-keys).
  # Both are excluded from the bulk ./ssh.d copy above.
  home.file.".ssh/config.d/host-identity.conf".source =
    pkgs.replaceVars ./ssh.d/config.d/host-identity.conf
      {
        sshKeysDir = sshPaths.secretsKeysDir;
      };
  home.file.".ssh/config.d/zones.d/github.conf".source =
    pkgs.replaceVars ./ssh.d/config.d/zones.d/github.conf
      {
        sshKeysDir = sshPaths.secretsKeysDir;
      };

  # Deploy keys to canonical per-user runtime secrets directories with proper permissions.
  #
  # On Darwin, the prepare/extract/ensure pipeline runs from
  # modules/darwin/ssh-keys-enrichment.nix as a nix-darwin system
  # postActivation step so ordering against sops-install-secrets is explicit.
  # We leave these entries empty on Darwin to avoid double-materialization.
  #
  # On NixOS the dedicated systemd units (ssh-keys-enrichment + ssh-extract-keys)
  # handle both steps; HM only needs to run its own user-context extract here
  # to land keys under the user home.
  home.activation = lib.mkIf pkgs.stdenv.hostPlatform.isLinux (
    let
      sshExtractKeysSplitExpFile = ndh.store.installScript {
        name = "ssh-extract-keys.split-exp.yq";
        source = ./ssh-key.d/ssh-extract-keys.split-exp.yq;
        mode = "0444";
      };

      sshKeyLifecycleTools = ndh.store.installBinScriptBundle "ssh-key-lifecycle-tools" {
        ssh-extract-keys = pkgs.replaceVars ./ssh-key.d/ssh-extract-keys.sh {
          nixBashTrampoline = nixBashTrampoline;
          loggerTag = loggerTagExtract;
          splitExpFile = sshExtractKeysSplitExpFile;
        };
        ssh-ensure-authorized-keys = pkgs.replaceVars ./ssh-key.d/ssh-ensure-authorized-keys.sh {
          nixBashTrampoline = nixBashTrampoline;
          loggerTag = loggerTagAuthorized;
        };
      };
    in
    {
      # System-managed path: consume profile-specific generated YAML.
      prepareGeneratedSSHKeysYaml = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        if [[ -r "${systemSplitProfileKeysYamlPath}" ]]; then
          install -m 0700 -d "$(dirname "${effectiveSSHKeysYamlPath}")"
          install -m 0400 "${systemSplitProfileKeysYamlPath}" "${effectiveSSHKeysYamlPath}"
          chown "${userName}:$(id -gn "${userName}" 2>/dev/null || echo "${userName}")" "${effectiveSSHKeysYamlPath}" 2>/dev/null || true
        else
          echo "missing system-generated profile keys YAML: ${systemSplitProfileKeysYamlPath}" >&2
          echo "profile.names=${toString profile.names}" >&2
          exit 1
        fi
      '';

      extractSSHKeys = lib.hm.dag.entryAfter [ "prepareGeneratedSSHKeysYaml" ] ''
        ${pkgs.bash}/bin/bash ${sshKeyLifecycleTools}/bin/ssh-extract-keys "${effectiveSSHKeysYamlPath}" "${perUserKeysDir}" "${userName}"
      '';

      # Ensure mutable authorized_keys exists (symlink-free) with strict perms
      ensureAuthorizedKeys = lib.hm.dag.entryAfter [ "extractSSHKeys" ] ''
        ${pkgs.bash}/bin/bash ${sshKeyLifecycleTools}/bin/ssh-ensure-authorized-keys
      '';
    }
  );

  # The system's revocation list here too (roles × keys S3a K3): `ssh -F` reads this file alone, and a
  # host the operator reaches must be cut exactly as root's connections are.
  programs.ssh.extraConfig = ''
    KnownHostsCommand ${knownHostsScript}
    EnableSSHKeysign yes
  ''
  + lib.optionalString (osConfig ? ndh.keysYaml) "RevokedHostKeys ${osConfig.ndh.keysYaml.krlFile}\n";
}
