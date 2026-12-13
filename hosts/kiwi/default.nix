let
  hostProfile = {
    hostName = "kiwi";
    hostAlias = "kiwi";
    form = "baremetal";
    nixosBootLoader = "systemd-boot";
    nixosBootstrapDebug = false;
  };

  profileModule = import ./profile.nix { inherit hostProfile; };
  nixosModule = import ./nixos.nix;
in
{
  inherit hostProfile profileModule;
  darwinExtraModules = [ ];
  nixosExtraModules = [ nixosModule ];
}
