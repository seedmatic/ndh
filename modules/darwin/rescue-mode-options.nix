{
  config,
  lib,
  self,
  ...
}:
{
  options.ndh.rescueMode = {
    target = lib.mkOption {
      type = lib.types.enum (builtins.attrNames self.netbootTargets);
      default = self.netbootDefaultTarget;
      description = "NetBoot target registered in flake/netboot-targets.nix.";
    };
    variant = lib.mkOption {
      type = lib.types.enum [
        "netrescue"
        "netinstall"
      ];
      description = "Serve rescue using the installed store, or a self-contained installer.";
    };
    netboot = lib.mkOption {
      type = lib.types.str;
      readOnly = true;
      default =
        self.netbootTargets.${config.ndh.rescueMode.target}.configurations.${config.ndh.rescueMode.variant};
      description = "NixOS configuration whose UKI the server serves, derived from target and variant.";
    };
  };
}
