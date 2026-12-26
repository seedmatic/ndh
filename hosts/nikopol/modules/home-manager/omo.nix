{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Fabric segment IPs are the canonical, routable addresses (via tailnet gateways).
  # On Darwin (desktop app on the VM) there is no local LiteLLM on :4000; reach the NixOS gateway via its fabric IP.
  # On NixOS (the host) the gateway is local.
  ndhContext = config._module.specialArgs.ndh.context or null;
  catalog = if ndhContext != null then ndhContext.catalog else { };
  fabricGateway = (catalog.netplan.baremetal.nikopol.netGateway or null);
  gatewayHost =
    if pkgs.stdenv.hostPlatform.isDarwin then
      (if fabricGateway != null then fabricGateway else "nixos.nikopol")
    else
      "127.0.0.1";
  modelsJson = builtins.toJSON {
    providers = {
      "nikopol" = {
        baseUrl = "http://${gatewayHost}:4000/v1";
        api = "openai-completions";
        apiKey = "ehlo";
        compat = {
          supportsDeveloperRole = false;
          supportsReasoningEffort = false;
        };
        models = [
          {
            id = "agent";
            name = "Agent (30B, local)";
            reasoning = false;
            input = [ "text" ];
            contextWindow = 131072;
            maxTokens = 4096;
          }
          {
            id = "agent-deep";
            name = "Agent Deep (30B, local)";
            reasoning = true;
            input = [ "text" ];
            contextWindow = 32768;
            maxTokens = 4096;
          }
          {
            id = "small";
            name = "Small (1.5B, local)";
            reasoning = false;
            input = [ "text" ];
            contextWindow = 16384;
            maxTokens = 1024;
          }
        ];
      };
      # aikey models go through the local LLM gateway, which retries what the ssh tunnel gaps drop.
      "aikey-nikopol" = {
        baseUrl = "http://${gatewayHost}:4000/v1";
        api = "openai-completions";
        apiKey = "ehlo";
        compat = {
          supportsDeveloperRole = false;
          supportsReasoningEffort = false;
        };
        models = [
          {
            id = "aikey-claude-sonnet-5-5";
            name = "Claude Sonnet 5.5 (Bedrock)";
            reasoning = false;
            input = [ "text" ];
            contextWindow = 1000000;
            maxTokens = 16384;
          }
          {
            id = "aikey-claude-opus-5-5";
            name = "Claude Opus 5.5 (Bedrock)";
            reasoning = true;
            input = [ "text" ];
            contextWindow = 1000000;
            maxTokens = 32768;
          }
          {
            id = "aikey-claude-haiku-4-5";
            name = "Claude Haiku 4.5 (Bedrock)";
            reasoning = false;
            input = [ "text" ];
            contextWindow = 200000;
            maxTokens = 16384;
          }
        ];
      };
      # The operator's Copilot plan through the same gateway (services.llmGateway.githubCopilot in ../../nixos.nix).
      "copilot-nikopol" = {
        baseUrl = "http://127.0.0.1:4000/v1";
        api = "openai-completions";
        apiKey = "ehlo";
        compat = {
          supportsDeveloperRole = false;
          supportsReasoningEffort = true;
        };
        models =
          map
            (m: {
              inherit (m) id name contextWindow;
              reasoning = true;
              input = [ "text" ];
              maxTokens = 32768;
            })
            [
              {
                id = "copilot-gemini-4-neon";
                name = "Gemini 4 Neon (Copilot)";
                contextWindow = 265536;
              }
              {
                id = "copilot-gemini-4-carbon";
                name = "Gemini 4 Carbon (Copilot)";
                contextWindow = 264000;
              }
              {
                id = "copilot-gemini-4-hydrogen";
                name = "Gemini 4 Hydrogen (Copilot)";
                contextWindow = 1048576;
              }
              {
                id = "copilot-gpt-6.1-sol";
                name = "GPT-6.1 Sol (Copilot)";
                contextWindow = 400000;
              }
              {
                id = "copilot-gpt-6-sol";
                name = "GPT-6 Sol (Copilot)";
                contextWindow = 400000;
              }
              {
                id = "copilot-claude-opus-5.5";
                name = "Claude Opus 5.5 (Copilot)";
                contextWindow = 328000;
              }
              {
                id = "copilot-claude-sonnet-5.5";
                name = "Claude Sonnet 5.5 (Copilot)";
                contextWindow = 328000;
              }
            ];
      };
    };
  };

  settingsJson = builtins.toJSON {
    defaultProvider = "nikopol";
    defaultModel = "agent";
    enabledModels = [
      "nikopol/*"
      "aikey-nikopol/*"
      "copilot-nikopol/*"
    ];
  };

  modelsJsonFile = pkgs.writeText "models.json" modelsJson;
  settingsJsonFile = pkgs.writeText "settings.json" settingsJson;
  omoJsoncFile = ./omo.jsonc;
in
{
  # Declarative omo (AI coding assistant) configuration for nikopol (corp Mac).
  # Two providers: local gateway (Qwen, :4000) and aikey gateway (Bedrock/Claude, :4001).
  home.activation.seedOmoConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    for spec in "models.json:${modelsJsonFile}" "settings.json:${settingsJsonFile}"; do
      name="''${spec%%:*}"
      src="''${spec#*:}"
      target="$HOME/.omo/agent/$name"
      if [ ! -e "$target" ]; then
        mkdir -p "$(dirname "$target")"
        install -m 0644 "$src" "$target"
      fi
    done
    # omo.jsonc lives at $HOME/.omo/omo.jsonc (not under agent/)
    if [ ! -e "$HOME/.omo/omo.jsonc" ]; then
      mkdir -p "$HOME/.omo"
      install -m 0644 "${omoJsoncFile}" "$HOME/.omo/omo.jsonc"
    fi
  '';
}
