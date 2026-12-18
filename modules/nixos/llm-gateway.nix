# NixOS module: LLM gateway (LiteLLM proxy only).
# LiteLLM runs here and proxies to a llama-swap instance.  On this fleet
# llama-swap is carried by the Darwin peers, so `remoteSwapUrl` points at
# one of them (e.g. http://darwin.nikopol:8000); a null value keeps the
# historical localhost default for single-host setups.
{
  config,
  pkgs,
  lib,
  ...
}:
with lib;

let
  cfg = config.services.llmGateway;
  svcUser = "llm-gateway";
  dataDir = cfg.dataDir;
  ndhPrefix = import ./systemd/ndh-prefix.nix { inherit lib; };
  modelsDir = "${dataDir}/models";
  configDir = "${dataDir}/config";

  swapSecret = "llama_swap_api_key";
  masterSecret = "litellm_master_key";
  goSecret = "opencode_go_api_key";
  aikeySecret = "aikey_api_key";
  copilotSecret = "github_copilot_access_token";

  secretDir = "/run/secrets";
  swapSecretPath = "${secretDir}/${swapSecret}";
  masterSecretPath = "${secretDir}/${masterSecret}";
  goSecretPath = "${secretDir}/${goSecret}";
  aikeySecretPath = "${secretDir}/${aikeySecret}";
  copilotSecretPath = "${secretDir}/${copilotSecret}";

  # LiteLLM's shared GitHub Copilot sign-in reads `access-token` from this directory and caches
  # its Copilot session next to it, so it must be writable by the service user.
  copilotTokenDir = "${dataDir}/github-copilot";

  sopsFile = cfg.sopsEncryptedFile;

  swapUrl = if cfg.remoteSwapUrl != null then cfg.remoteSwapUrl else "http://localhost:8000";

  # opencode_go (used by the go-* models) needs LiteLLM >= 1.109: nixpkgs'
  # default python3 set carries 1.108.0, while overlays/python313.nix pins
  # 1.110.0.  Keep the gateway on the pinned one so those deployments load.
  litellm = pkgs.python313Packages.litellm;

  aikeyModels =
    if cfg.aikeyGatewayUrl != null then
      lib.concatMapStringsSep "\n" (line: if line == "" then line else "  " + line) (
        lib.splitString "\n" ''
          # Bedrock/Claude models aggregated from the aikey gateway (${cfg.aikeyGatewayUrl}),
          # exposed as aikey-<model> so the provider shows in the model name.
          - model_name: aikey-claude-haiku-4-5
            litellm_params:
              model: openai/claude-haiku-4-5
              api_base: ${cfg.aikeyGatewayUrl}/v1
              api_key: os.environ/AIKEY_API_KEY

          - model_name: aikey-claude-sonnet-4-5
            litellm_params:
              model: openai/claude-sonnet-4-5
              api_base: ${cfg.aikeyGatewayUrl}/v1
              api_key: os.environ/AIKEY_API_KEY

          - model_name: aikey-claude-sonnet-5-5
            litellm_params:
              model: openai/claude-sonnet-5-5
              api_base: ${cfg.aikeyGatewayUrl}/v1
              api_key: os.environ/AIKEY_API_KEY

          - model_name: aikey-claude-opus-5-5
            litellm_params:
              model: openai/claude-opus-5-5
              api_base: ${cfg.aikeyGatewayUrl}/v1
              api_key: os.environ/AIKEY_API_KEY

        ''
      )
    else
      "";

  # GitHub Copilot models served with the operator's own Copilot plan, exposed as copilot-<model>.
  # reasoning_effort is not in LiteLLM's github_copilot param map, so it is allowed explicitly.
  copilotModels = lib.optionalString cfg.githubCopilot.enable (
    lib.concatMapStrings (model: ''
      ${"  "}- model_name: copilot-${model}
          litellm_params:
            model: github_copilot/${model}
            allowed_openai_params: [reasoning_effort]

    '') cfg.githubCopilot.models
  );

  # Config template externalised in llm-gateway.d/.
  litellmConfig = pkgs.replaceVars ./llm-gateway.d/litellm-config.yaml {
    SWAP_URL = swapUrl;
    AIKEY_MODELS = aikeyModels;
    COPILOT_MODELS = copilotModels;
  };

  opencodeSessionHookDir = pkgs.writeTextDir "opencode_session_hook.py" (
    builtins.readFile ./llm-gateway.d/opencode_session_hook.py
  );

  litellmLauncher = pkgs.writeShellScript "litellm-launcher" ''
    set -euo pipefail
    export PATH="${pkgs.python313}/bin:${litellm}/bin:$PATH"
    export PYTHONPATH="${opencodeSessionHookDir}''${PYTHONPATH:+:$PYTHONPATH}"
    if [ -r "${swapSecretPath}" ]; then
      export LLAMA_SWAP_API_KEY="$(tr -d '[:space:]' < "${swapSecretPath}")"
    fi
    if [ -r "${masterSecretPath}" ]; then
      export LITELLM_MASTER_KEY="$(tr -d '[:space:]' < "${masterSecretPath}")"
    fi
    if [ -r "${goSecretPath}" ]; then
      export OPENCODE_GO_API_KEY="$(tr -d '[:space:]' < "${goSecretPath}")"
      # One OpenCode account key serves Go and Zen; Zen deployments read OPENCODE_API_KEY.
      export OPENCODE_API_KEY="$OPENCODE_GO_API_KEY"
    fi
    if [ -r "${aikeySecretPath}" ]; then
      export AIKEY_API_KEY="$(tr -d '[:space:]' < "${aikeySecretPath}")"
    fi
    if [ -r "${copilotSecretPath}" ]; then
      install -m 0600 /dev/null "${copilotTokenDir}/access-token"
      tr -d '[:space:]' < "${copilotSecretPath}" > "${copilotTokenDir}/access-token"
      export GITHUB_COPILOT_TOKEN_DIR="${copilotTokenDir}"
    fi
    for i in $(seq 1 30); do
      if ${pkgs.curl}/bin/curl -fsS ${swapUrl}/health >/dev/null 2>&1; then break; fi
      sleep 2
    done
    exec ${litellm}/bin/litellm \
      --config /etc/llm-gateway/litellm-config.yaml \
      --host 0.0.0.0 \
      --port 4000
  '';
in
{
  options.services.llmGateway = {
    enable = mkEnableOption "LLM gateway (LiteLLM proxy) on this NixOS host";

    dataDir = mkOption {
      type = types.str;
      default = "/var/lib/llm-gateway";
      description = "State directory holding model weights and runtime data.";
    };

    sopsEncryptedFile = mkOption {
      type = types.path;
      default = null;
      description = "Path to sops-encrypted secrets file.";
    };

    aikeyGatewayUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "Base URL of an aikey/Bedrock gateway to aggregate.";
    };

    remoteSwapUrl = mkOption {
      type = types.nullOr types.str;
      default = null;
      description = "URL of the llama-swap instance to proxy (usually a Darwin peer).";
    };

    githubCopilot = {
      enable = mkEnableOption "GitHub Copilot models, signed in with the token in llm/github_copilot_access_token";

      models = mkOption {
        type = types.listOf types.str;
        default = [ ];
        example = [ "gemini-4-neon" ];
        description = "Copilot model ids to expose, each as copilot-<id>.";
      };
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [
      litellm
      pkgs.curl
      pkgs.python313
    ];

    users.users.${svcUser} = {
      isSystemUser = true;
      group = svcUser;
      home = dataDir;
      createHome = true;
    };
    users.groups.${svcUser} = { };

    sops.secrets.${swapSecret} = {
      sopsFile = cfg.sopsEncryptedFile;
      key = "llm/llama_swap_api_key";
      owner = svcUser;
      mode = "0400";
    };
    sops.secrets.${masterSecret} = {
      sopsFile = cfg.sopsEncryptedFile;
      key = "llm/litellm_master_key";
      owner = svcUser;
      mode = "0400";
    };
    sops.secrets.${goSecret} = {
      sopsFile = cfg.sopsEncryptedFile;
      key = "llm/opencode_go_api_key";
      owner = svcUser;
      mode = "0400";
    };
    sops.secrets.${aikeySecret} = {
      sopsFile = cfg.sopsEncryptedFile;
      key = "llm/aikey_api_key";
      owner = svcUser;
      mode = "0400";
    };

    sops.secrets.${copilotSecret} = mkIf cfg.githubCopilot.enable {
      sopsFile = cfg.sopsEncryptedFile;
      key = "llm/github_copilot_access_token";
      owner = svcUser;
      mode = "0400";
    };

    environment.etc."llm-gateway/litellm-config.yaml" = {
      source = litellmConfig;
      mode = "0644";
    };

    systemd.services = {
      ${ndhPrefix.mkNdhUnitName "llm-litellm"} = {
        description = "LiteLLM proxy";
        after = [
          "network.target"
          "sops-install-secrets.service"
        ];
        wants = [ "sops-install-secrets.service" ];
        wantedBy = [ "multi-user.target" ];
        # LiteLLM reads the config once at start: restart it when the generated file changes.
        restartTriggers = [ litellmConfig ];
        serviceConfig = {
          Type = "simple";
          User = svcUser;
          Group = svcUser;
          ExecStart = "${litellmLauncher}";
          Restart = "always";
          RestartSec = 5;
        };
      };
    };

    systemd.tmpfiles.rules = [
      "d ${dataDir} 0755 ${svcUser} ${svcUser} -"
      "d ${modelsDir} 0755 ${svcUser} ${svcUser} -"
      "d ${configDir} 0755 ${svcUser} ${svcUser} -"
      "d ${copilotTokenDir} 0700 ${svcUser} ${svcUser} -"
    ];

    # Ensure /etc/llm-gateway/litellm-config.yaml exists (provided by environment.etc).
  };
}
