{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.ndh.senpiClient;
in
{
  options.ndh.senpiClient = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable senpi client (attach to a remote host daemon over TCP).";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "nixos.bioskop";
      description = "Remote senpi daemon host to attach to.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 7337;
      description = "TCP port of the remote senpi daemon's tcp-bridge.";
    };
  };

  config = lib.mkIf cfg.enable {
    home.sessionVariables = {
      SENPI_REMOTE_HOST = cfg.host;
      SENPI_REMOTE_PORT = toString cfg.port;
    };

    home.packages = [
      (pkgs.writeShellApplication {
        name = "senpi-attach";
        runtimeInputs = [ pkgs.omo-ai ];
        text = ''
          exec omo --attach "${cfg.host}:${toString cfg.port}" "$@"
        '';
      })
    ];
  };
}
