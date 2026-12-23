{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.ndh.cra or { enable = true; };
  enable = cfg.enable or true;
in
{
  options.ndh.cra = {
    enable = mkOption {
      type = types.bool;
      default = true;
      description = "Install Cra (Arc-replacement browser, Chromium engine, built-in MCP server for local agents) into ~/Applications.";
    };
  };

  config = mkIf enable {
    home.file."Applications/Cra.app" = {
      source = "${pkgs.cra}/Applications/Cra.app";
      recursive = true;
    };

    home.packages = [ pkgs.cra ];
  };
}
