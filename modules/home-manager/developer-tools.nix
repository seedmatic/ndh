# Common home-manager-scope developer tools.
# Enables Cra (Arc-replacement browser, Chromium engine, built-in MCP server for local agents).
# Host-specific omo provider config is imported separately by each host
# (hosts/<host>/modules/home-manager/omo.nix).
{
  config,
  lib,
  pkgs,
  ...
}:

{
  imports = [
    ./cra.nix
  ];

  ndh.cra.enable = true;
}
