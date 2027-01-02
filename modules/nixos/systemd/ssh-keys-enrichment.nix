{
  config,
  pkgs,
  lib,
  ndh,
  ndhSystemd,
  worktreePath,
  ...
}:
let
  ndhContext = ndh.context;
  ndhCommon = (worktreePath.of "modules/.common.d");
  ndhHm = (worktreePath.of "modules/home-manager");
  nixBashTrampoline = "${ndhContext.nixBashTrampoline}";
  catalog = ndhContext.catalog;
  keysTargetUnit = "keys.target";
  hasSopsInstallSecretsService = builtins.hasAttr "sops-install-secrets" config.systemd.services;
  contributedTargetName = ndhSystemd.contributedTargetName;
  profileUserName =
    if config ? profile && config.profile ? user && config.profile.user ? name then
      config.profile.user.name
    else
      "root";
  # v2 profile membership (list). Bringup forces [ "bringup" ]; runtime
  # hosts default to [ "system" "user" ]. See modules/nixos/bringup-minimal-
  # system.nix for the bringup override.
  profileNames =
    if config ? profile && config.profile ? names && config.profile.names != [ ] then
      config.profile.names
    else
      [
        "system"
        "user"
      ];
  decryptedSSHKeysYamlPath = config.sshPaths.runtimeSecretsKeysYaml;
  # Outside the sops-install-secrets namespace so that unit's strict
  # directory-replacement sweep does not nuke our enrichment outputs.
  enrichedKeysDir = "/run/ndh/ssh-keys.d";
  generatedKeysYamlPath = "${enrichedKeysDir}/keys.generated.yaml";
  generatedSystemKeysYamlPath = "${enrichedKeysDir}/system.yaml";
  authorizedPrincipalsInputPath = "${config.opensshPolicy.canonicalCommandDir}/authorized-principals-command.yaml";
  profileKeysYamlPathFor = profile: "${enrichedKeysDir}/profiles/${profile}.yaml";

  hasUserProfile = builtins.elem "user" profileNames;

  # v2: single catalog user; profile name no longer drives OS user lookup.
  profileOwnerName =
    if catalog ? user && catalog.user ? name && catalog.user.name != null then
      catalog.user.name
    else
      profileUserName;

  loggerTagEnrich = "nixos.services.ssh-keys-enrichment.enrichSSHKeysYaml";
  loggerTagSplit = "nixos.services.ssh-keys-enrichment.splitSSHKeysYaml";
  loggerTagExtract = "nixos.services.ssh-keys-enrichment.extractSSHKeys";
  loggerTagTrustedUserCa = "nixos.services.ssh-keys-enrichment.trustedUserCa";

  sshExtractKeysSplitExpFile = ndh.store.runCommand "ssh-extract-keys.split-exp.yq" { } ''
    install -m 0444 "${ndhHm}/ssh-key.d/ssh-extract-keys.split-exp.yq" "$out"
  '';

  sshKeysEnrichmentTools = ndh.store.installBinScriptBundle "ssh-keys-enrichment-tools" {
    ssh-enrich-keys-yaml = pkgs.replaceVars "${ndhCommon}/ssh-keys.d/ssh-enrich-keys-yaml.sh" {
      nixBashTrampoline = nixBashTrampoline;
      loggerTag = loggerTagEnrich;
    };
    ssh-split-keys-yaml = pkgs.replaceVars "${ndhCommon}/ssh-keys.d/ssh-split-keys-yaml.sh" {
      nixBashTrampoline = nixBashTrampoline;
      loggerTag = loggerTagSplit;
    };
    ssh-trusted-user-ca = pkgs.replaceVars "${ndhCommon}/ssh-keys.d/ssh-trusted-user-ca.sh" {
      nixBashTrampoline = nixBashTrampoline;
      loggerTag = loggerTagTrustedUserCa;
    };
    # ssh-extract-keys carries an extra @splitExpFile@ substitution but shares
    # the same activation pipeline + logger shape, so bundle it alongside.
    ssh-extract-keys = pkgs.replaceVars "${ndhHm}/ssh-key.d/ssh-extract-keys.sh" {
      nixBashTrampoline = nixBashTrampoline;
      loggerTag = loggerTagExtract;
      splitExpFile = sshExtractKeysSplitExpFile;
    };
  };
in
{
  # A keys.yaml-only change touches no unit, so neither the enrichment (a oneshot) nor sshd (which
  # loads its host keys and certificates at start) would rerun: sops-nix restarts both instead.
  config.sops.secrets = lib.mkIf (config.sops.age.keyFile != null) {
    "ssh-keys.yaml".restartUnits = [
      "${ndhSystemd.mkUnitName "ssh-keys-enrichment"}.service"
    ]
    ++ lib.optional config.services.openssh.enable "sshd.service";
  };

  config.systemd.services.${ndhSystemd.mkUnitName "ssh-keys-enrichment"} =
    lib.mkIf (config.sops.age.keyFile != null)
      {
        description = "Provision system linux-builder key from decrypted secrets (@codebase)";
        wantedBy = [ contributedTargetName ];
        requires = [
          keysTargetUnit
        ]
        ++ lib.optionals hasSopsInstallSecretsService [ "sops-install-secrets.service" ];
        after = [
          keysTargetUnit
        ]
        ++ lib.optionals hasSopsInstallSecretsService [ "sops-install-secrets.service" ];
        before = [ "sshd.service" ];
        path = with pkgs; [
          bash
          coreutils
          findutils
          gawk
          gnugrep
          gnused
          openssh
          inetutils
          yq-go
          # step-cli signs tls-server x509 leaves when a key declares
          # `cert_usage: [tls-server]`; benign overhead when no such key is
          # present (shelled out only on demand).
          step-cli
        ];
        serviceConfig = {
          Type = "oneshot";
          User = "root";
          Group = "root";
        };
        script = ''
          set -euo pipefail

          # Standalone hosts (SOPS disabled) have no ssh-keys.yaml secret: skip
          # enrichment gracefully instead of failing the unit.
          if [ ! -s "${decryptedSSHKeysYamlPath}" ]; then
            echo "[ssh-keys-enrichment] no ssh-keys.yaml secret present (SOPS disabled?); skipping enrichment"
            exit 0
          fi

          # Pre-create the split output directory tree so that enrichment/split
          # scripts can always write their outputs even on first boot.
          install -d -m 0755 "${enrichedKeysDir}" "${enrichedKeysDir}/profiles"

          # 1. Enrich the decrypted sops yaml into keys.generated.yaml.
          ${pkgs.bash}/bin/bash ${sshKeysEnrichmentTools}/bin/ssh-enrich-keys-yaml \
            "${decryptedSSHKeysYamlPath}" \
            "${generatedKeysYamlPath}" \
            "${profileOwnerName}"

          # 2. Split into per-profile yamls (one invocation per profile name
          #    in profile.names). Each run emits the same system.yaml
          #    (system-scope filter) plus one profiles/<name>.yaml (filter by
          #    that profile's membership).
          ${lib.concatMapStringsSep "\n" (p: ''
            ${pkgs.bash}/bin/bash ${sshKeysEnrichmentTools}/bin/ssh-split-keys-yaml \
              "${generatedKeysYamlPath}" \
              "${generatedSystemKeysYamlPath}" \
              "${profileKeysYamlPathFor p}" \
              "${profileOwnerName}" \
              "${p}"
          '') profileNames}

          # Pre-extract principals for AuthorizedPrincipalsCommand into a
          # non-secret input file.  The file contains only public principal
          # names (e.g. "operator", "linux-builder") — no keys, no secrets —
          # so it is world-readable (mode 0644).  Restricting it to the
          # `_sshd` group (the previous policy) silently broke cert auth:
          # sshd's default AuthorizedPrincipalsCommandUser is `nobody`,
          # `nobody` is not in `_sshd`, the command's `[[ ! -r $INPUT_FILE ]]`
          # branch fired, it emitted only `$USER_NAME` (i.e. "root"), the
          # cert's principal (`operator`) did not match, and sshd logged
          # "ED25519-CERT key is not allowed" with no further diagnostic.
          install -d -m 0755 "$(dirname "${authorizedPrincipalsInputPath}")"
          principals_input_tmp="$(mktemp)"
          ${pkgs.yq-go}/bin/yq eval '
            {
              "principals": (
                [
                  (
                    .keys // {}
                    | to_entries
                    | .[]
                    | .value.principals // []
                    | select(tag == "!!seq")
                    | .[]
                  ),
                  (
                    .keys // {}
                    | to_entries
                    | .[]
                    | .value.principals // {}
                    | select(tag == "!!map")
                    | keys
                    | .[]
                  )
                ]
                | flatten
                | map(select(. != null and . != ""))
                | sort
                | unique
              )
            }
          ' "${generatedKeysYamlPath}" > "$principals_input_tmp"
          install -m 0644 "$principals_input_tmp" "${authorizedPrincipalsInputPath}"
          rm -f "$principals_input_tmp"

          # 3. Materialize extract artifacts into sshPaths.systemKeysDir
          #    (root-owned). The system-scope pass always runs — on bringup it
          #    covers nix-store / linux-builder; on full runtime it covers every
          #    key/cert that sshd or nix-daemon needs at boot. Passing the same
          #    dir for userOutputDir + systemPrivateOutputDir means every
          #    artifact (privates, pubs, authority pubs, certs) lands in one
          #    well-named place instead of a second scratch tree.
          #
          #    Feed generatedSystemKeysYamlPath (system-profile filtered) so
          #    keys outside the system profile don't spill their pubs here.
          #    A guest that only receives (nixStoreIdentity.outbound off) gets no nix-store client key: its
          #    sshd checks an inbound request against the authority and the principals, never this private.
          ${
            if config.nixStoreIdentity.outbound then
              ''systemKeysInput="${generatedSystemKeysYamlPath}"''
            else
              ''
                # Beside its source, in the same root-only directory: it holds the other keys' privates.
                systemKeysInput="$(mktemp "$(dirname "${generatedSystemKeysYamlPath}")/system-keys.XXXXXX")"
                trap 'rm -f "$systemKeysInput"' EXIT
                ${pkgs.yq-go}/bin/yq eval 'del(.keys["${config.nixStoreIdentity.inboundUserName}"])' \
                  "${generatedSystemKeysYamlPath}" > "$systemKeysInput"
                rm -f "${config.nixStoreIdentity.keyPath}" "${config.nixStoreIdentity.certPath}"
              ''
          }
          ${pkgs.bash}/bin/bash ${sshKeysEnrichmentTools}/bin/ssh-extract-keys \
            "$systemKeysInput" \
            "${config.sshPaths.systemKeysDir}" \
            root \
            "${config.sshPaths.systemKeysDir}"
          ${lib.optionalString (!config.nixStoreIdentity.outbound) ''
            rm -f "$systemKeysInput"
            trap - EXIT
          ''}

          ${lib.optionalString hasUserProfile ''
            # User-scope pass: populate sshPaths.secretsKeysDir for HM consumers.
            # Skipped on bringup (profile.names = [ "bringup" ]) — no HM user
            # consumer and catalog.user.name need not exist as an OS account.
            #
            # Deliberately NOT passing sshPaths.systemKeysDir as the 4th arg
            # (systemPrivateOutputDir).  A previous revision did, which made
            # the user pass wipe + re-populate the system-owned tree as a
            # side effect; the user pass's full-yaml input included keys the
            # system pass had already extracted, so the user pass clobbered
            # the system dir's cert files and left the system tree with only
            # privates + cross-tree cert symlinks pointing into the user
            # home.  Omitting the 4th arg keeps the user pass in its own
            # lane: it only writes sshPaths.secretsKeysDir and never touches
            # sshPaths.systemKeysDir.
            ${pkgs.bash}/bin/bash ${sshKeysEnrichmentTools}/bin/ssh-extract-keys \
              "${generatedKeysYamlPath}" \
              "${config.sshPaths.secretsKeysDir}" \
              "${profileOwnerName}"
          ''}

          # 4. The aggregate TrustedUserCAKeys file, in place.
          ${pkgs.bash}/bin/bash ${sshKeysEnrichmentTools}/bin/ssh-trusted-user-ca "${config.sshPaths.systemKeysDir}"

          # 5. Materialize authorizedKeysDir/<user> from EVERY published generation of
          #    the operator pubkey. The earlier system.activationScripts.sshGroupKeys
          #    pass reads sshPaths.secretsKeysDir which is the user home — empty on
          #    the very first boot, so authorized_keys was never written and sshd
          #    rejected pubkey auth until the operator pasted the key by hand.
          #    Doing this from the enrichment unit (root-owned, before=sshd.service)
          #    ensures the file is populated on every boot from the canonical
          #    system-keys source of truth.
          #
          #    N lines, not one: this file is the fallback for when the certificate
          #    chain does not apply, and during a renewal the two generations are
          #    published side by side. The retiring generation carries a `-YY-MM-DD`
          #    segment, which is why the second pattern is shaped the way it is — it
          #    cannot match a `-cert.pub`.
          authorized_keys_tmp="$(mktemp)"
          for pub in \
            "${config.sshPaths.systemKeysDir}/${config.sshPaths.keyName}.pub" \
            "${config.sshPaths.systemKeysDir}/${config.sshPaths.keyName}"-[0-9][0-9]-[0-9][0-9]-[0-9][0-9].pub; do
            [ -s "$pub" ] || continue
            cat "$pub" >> "$authorized_keys_tmp"
          done
          if [ -s "$authorized_keys_tmp" ]; then
            install -d -m 0755 "${config.opensshPolicy.authorizedKeysDir}"
            install -m 0644 "$authorized_keys_tmp" \
              "${config.opensshPolicy.authorizedKeysDir}/${config.profile.user.name}"
            install -m 0644 "$authorized_keys_tmp" \
              "${config.opensshPolicy.authorizedKeysDir}/root"
          fi
          rm -f "$authorized_keys_tmp"
        '';
      };
}
