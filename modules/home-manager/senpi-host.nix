{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ndh.senpi;
  senpiPlugin = import ./senpi.d/package.nix { inherit pkgs; };
  ndhPrefix = import ../nixos/systemd/ndh-prefix.nix { inherit lib; };
  unitName = ndhPrefix.mkNdhUnitName "senpi-tcp-bridge";
  # Wrap omo so Bun.secrets can dlopen libsecret without polluting the
  # whole user session (LD_LIBRARY_PATH scoped to the omo process only).
  # Guarded for non-Linux: omo uses the native keychain there.
  omoWrapped =
    if pkgs.stdenv.hostPlatform.isLinux then
      pkgs.writeShellApplication {
        name = "omo";
        text = ''
          export LD_LIBRARY_PATH="${pkgs.libsecret}/lib''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
          exec ${pkgs.omo-ai}/bin/omo "$@"
        '';
      }
    else
      pkgs.omo-ai;
in
{
  options.ndh.senpi = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable senpi host (daemon, plugin copy with tcp-bridge, gnome-keyring).";
    };
    tcpBridge = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run the senpi TCP bridge as a user service.";
      };
      port = lib.mkOption {
        type = lib.types.port;
        default = 7337;
        description = "TCP port for the senpi TCP bridge.";
      };
      host = lib.mkOption {
        type = lib.types.str;
        default = "0.0.0.0";
        description = "Bind address for the senpi TCP bridge.";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Linux-only: Bun.secrets needs libsecret available to omo. We do NOT
    # set a global LD_PRELOAD/LD_LIBRARY_PATH in the session (that would touch
    # every executable); instead omo is wrapped (omoWrapped) and the daemon
    # units set LD_LIBRARY_PATH themselves.
    home.packages = lib.mkIf pkgs.stdenv.hostPlatform.isLinux [
      pkgs.libsecret
      pkgs.gnome-keyring
      pkgs.glib
      omoWrapped
    ];

    services.gnome-keyring.enable = lib.mkIf pkgs.stdenv.hostPlatform.isLinux true;

    # Copy the senpi plugin (with tcp-bridge extension) to a user-owned directory.
    home.activation.seedOmoPlugin = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      plugin_src="${senpiPlugin}"
      plugin_dst="$HOME/.omo/agent/plugin"
      marker="$plugin_dst/.ndh-senpi-plugin-path"
      if [ ! -f "$marker" ] || [ "$(cat "$marker" 2>/dev/null)" != "$plugin_src" ]; then
        rm -rf "$plugin_dst"
        mkdir -p "$plugin_dst"
        cp -r "$plugin_src"/. "$plugin_dst"/
        chmod -R u+w "$plugin_dst"
        printf '%s' "$plugin_src" > "$marker"
      fi
    '';

    # Run the TCP bridge as a standalone user service (the Pi extension does not
    # execute inside the host-supervisor process).
    systemd.user.services.${unitName} =
      lib.mkIf (pkgs.stdenv.hostPlatform.isLinux && cfg.tcpBridge.enable)
        {
          Unit = {
            Description = "Senpi TCP bridge (RPC Unix socket -> TCP)";
            After = [ "default.target" ];
          };
          Service = {
            Environment = [
              "LD_LIBRARY_PATH=${pkgs.libsecret}/lib"
              "SENPI_TCP_BRIDGE_PORT=${toString cfg.tcpBridge.port}"
              "SENPI_TCP_BRIDGE_HOST=${cfg.tcpBridge.host}"
              "SENPI_RPC_SOCKET=%h/.omo/agent/rpc/rpc.sock"
            ];
            ExecStart = "${pkgs.nodejs}/bin/node ${senpiPlugin}/extensions/tcp-bridge.js";
            Restart = "on-failure";
            RestartSec = 2;
          };
          Install = {
            WantedBy = [ "default.target" ];
          };
        };

    # Override the (broken) omo-session-host service to use the user-owned launch spec,
    # so the daemon loads the product plugin and tcp-bridge extension.
    systemd.user.services.omo-session-host = {
      Service = {
        ExecStart = lib.mkForce "${omoWrapped}/bin/omo host ensure --launch-spec %h/.omo/agent/plugin/daemon-launch-spec.json";
      };
    };
  };
}
