{
  config,
  lib,
  pkgs,
  ...
}:
{
  options.ndh.senpiHost = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable senpi host firewall (TCP bridge port).";
    };
    tcpBridgePort = lib.mkOption {
      type = lib.types.port;
      default = 7337;
      description = "TCP port opened for the senpi TCP bridge.";
    };
  };

  config = lib.mkIf config.ndh.senpiHost.enable {
    networking.firewall.allowedTCPPorts = [ config.ndh.senpiHost.tcpBridgePort ];
  };
}
