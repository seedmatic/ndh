{
  config,
  pkgs,
  lib,
  worktreePath,
  osConfig ? { },
  ...
}:
let
  specialArgs =
    if config ? _module && config._module ? specialArgs then config._module.specialArgs else { };
  nixBashTrampoline =
    if
      specialArgs ? ndh && specialArgs.ndh ? context && specialArgs.ndh.context ? nixBashTrampoline
    then
      "${specialArgs.ndh.context.nixBashTrampoline}"
    else
      "${worktreePath.runtimeFile "modules/.common.d/shell.d/nix-bash-trampoline.sh"}";
  profile = config._module.specialArgs.profile;
  hostProfile = profile.host or { };
  # The host that holds the git-bare-store, derived from the evaluated profile
  # (hostAlias when set, else hostName) — never hardcoded, so a host that is not
  # bioskop (e.g. nikopol, or a guest whose store lives on its darwin host) does
  # not inherit bioskop's store identity.
  bareStoreHost =
    if (hostProfile ? hostAlias && hostProfile.hostAlias != null && hostProfile.hostAlias != "") then
      hostProfile.hostAlias
    else
      (hostProfile.hostName or "bioskop");
  userName = profile.user.name;
  userEmail = profile.email;
  sshPaths = config.sshPaths;
  # github-signing.pub / github-signing-hyland.pub are per-key public
  # files that the ssh-extract-keys split-exp routes to
  # `target_dir = "user"` → `secretsKeysDir`, alongside their private
  # counterparts.  Only authority CA pubs and certs land in
  # `authoritySecretsDir`; this used to point there and read missing
  # files.  See modules/home-manager/ssh-key.d/ssh-extract-keys.split-exp.yq.
  hostKeysDir = sshPaths.secretsKeysDir;
  signingKeysDir = sshPaths.secretsKeysDir;
  allowedSignersFile = "${config.xdg.configHome}/git/github_allowed_signers";
  # The rke2lab bots commit as rke2lab+<tool>@<authority domain> and sign with their OWN key, which
  # vouches for that identity pattern only — never with the operator's, which leaves the operator seat for
  # no one. Read from keys.yaml at evaluation: the key has no profile, so no host holds its .pub.
  # Empty until the key's first slot exists, and then a bot commit is simply not trusted.
  keysYaml = osConfig.ndh.keysYaml or null;
  botSigners =
    let
      key = keysYaml.keys.rke2lab-bot-signing or { };
      domain = keysYaml.authorities.mammoth-skate.domain or null;
      publics = lib.filter (p: p != "" && !(lib.hasPrefix "ENC[" p)) (
        map (slot: slot.public or "") (lib.attrValues (key.slots or { }))
      );
    in
    lib.optionals (keysYaml != null && domain != null) (
      map (p: ''rke2lab+*@${domain} namespaces="git" ${key.type or "ssh-ed25519"} ${p}'') publics
    );
  systemCaBundle = config.home.sessionVariables.SSL_CERT_FILE;
  # The machine that holds the git-bare-store others reach over ssh://<it>/… (the claude-home
  # registry's descriptors name it). There, git rewrites those URLs to the local path instead of
  # opening ssh to itself; elsewhere the URL must stay ssh.
  onBareStoreHost = (osConfig.networking.hostName or null) == bareStoreHost;
  loggerTag = "home-manager.activationScripts.${userName}.generateAllowedSigners";
in
{
  imports = [
    ./git.d/sops.nix
    (worktreePath.of "modules/.common.d/ssh-paths.nix")
  ];

  home.packages = [ pkgs.github-cli ];

  programs.git = {
    enable = true;

    signing = {
      key = "${signingKeysDir}/github-signing.pub";
      format = "ssh";
      # Signing goes through the agent, which only the operator seats (the Macs) hold: the agent is never forwarded, so a
      # Linux guest commits unsigned and the work is signed and pushed from the operator seat.
      signByDefault = pkgs.stdenv.hostPlatform.isDarwin;
    };

    settings = {
      user = {
        name = userName;
        email = userEmail;
      };

      commit.verbose = true;
      credential.helper =
        if pkgs.stdenvNoCC.isDarwin then "osxkeychain" else "cache --timeout=1000000000";
      fetch.prune = true;
      http.sslVerify = true;
      http.sslCAInfo = systemCaBundle;
      init.defaultBranch = "main";
      core.hooksPath = "${config.xdg.configHome}/git/hooks";
      gh-get.root = "/var/lib/git";
      pull.rebase = true;
      # Link worktrees with relative paths so bare/worktree pairs stay portable
      # across hosts and mount points (darwin export vs nixos /Volumes or /srv/darwin).
      worktree.useRelativePaths = true;
      # false rather than omitted, so it reads as a decision. With it on, an annotated tag git
      # considers reachable from a pushed ref travels with the push, which quietly publishes
      # local-only refs to a shared repository. That is not hypothetical: three
      # `backup/pre-linearise/*` tags, taken to protect the old tips before rewriting a branch
      # stack, landed on a team remote and had to be deleted again. Pushing a tag is now
      # deliberate — `git push origin <tag>`, or `--tags`.
      push.followTags = false;
      push.autoSetupRemote = true;
      rebase.autoStash = true;
      commit.gpgSign = true;
      gpg.ssh.allowedSignersFile = allowedSignersFile;
      url = lib.mkIf onBareStoreHost {
        "file:///Volumes/git-bare-store/".insteadOf = "ssh://${bareStoreHost}/Volumes/git-bare-store/";
      };

      alias = {
        fix = "commit --amend --no-edit";
        ignore = "!gi() { curl -sL https://www.toptal.com/developers/gitignore/api/$@ ;}; gi";
        oops = "reset HEAD~1";
        sub = "submodule update --init --recursive";
      };
    };

    includes = [
      { path = "config.d/signing"; }
      { path = "dotfiles"; }
      { path = "devcontainer"; }
      { path = "local"; }
    ];

    lfs.enable = true;
  };

  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      side-by-side = true;
      line-numbers = true;
      light = true;
    };
  };

  programs.difftastic.enable = false;

  xdg.configFile = {
    "git" = {
      source = lib.fileset.toSource {
        root = ./git.d;
        fileset = lib.fileset.difference (lib.fileset.fromSource ./git.d) (
          lib.fileset.unions [
            ./git.d/sops
            ./git.d/sops.d
            ./git.d/sops.sh
            ./git.d/sops.nix
            ./git.d/git-sops-diff.nix
            ./git.d/hooks/tests
            ./git.d/tests
          ]
        );
      };
      recursive = true;
    };

    # Only the includeIf block here
    "git/config.d/signing" = {
      # Use absolute path so includeIf resolution is independent of current file location.
      text = ''
        [includeIf "gitdir/i:**/HylandExperience/**"]
          path = "${config.xdg.configHome}/git/config.d/signing@hyland"
        [includeIf "gitdir/i:**/HylandSoftware/**"]
          path = "${config.xdg.configHome}/git/config.d/signing@hyland"
        [includeIf "gitdir/i:**/HylandPlatformConfiguration/**"]
          path = "${config.xdg.configHome}/git/config.d/signing@hyland"
        [includeIf "gitdir/i:**/Alfresco/**"]
          path = "${config.xdg.configHome}/git/config.d/signing@hyland"
        [includeIf "gitdir:${config.home.homeDirectory}/.pitwall/boards/**"]
          path = "${config.xdg.configHome}/git/config.d/pitwall"
      '';
    };

    # Pitwall board clones (team PR channel of the Hyland CCR infra team) commit as the person, at work; each clone signs
    # with its own agent key, set locally by `pitwall init`, which the signing guard checks against the agent name.
    "git/config.d/pitwall" = {
      text = ''
        [user]
            name = Stephane Lacoin (aka nxmatic)
            email = stephane.lacoin@hyland.com
      '';
    };

    "git/config.d/signing@hyland" = {
      text = ''
        [user]
            email = stephane.lacoin@hyland.com
            signingkey = ${signingKeysDir}/github-signing-hyland.pub
      '';
    };
  };

  home.activation.generateAllowedSigners =
    let
      generateAllowedSignersScript = pkgs.replaceVars ./git.d/generate-allowed-signers.sh {
        nixBashTrampoline = nixBashTrampoline;
        allowedSignersFile = allowedSignersFile;
        hostKeysDir = hostKeysDir;
        botSignersFile = pkgs.writeText "bot-allowed-signers" (
          lib.concatMapStrings (l: l + "\n") botSigners
        );
        loggerTag = loggerTag;
      };
    in
    lib.hm.dag.entryAfter [ "writeBoundary" "extractSSHKeys" ] ''
      ${pkgs.bash}/bin/bash ${generateAllowedSignersScript}
    '';
}
