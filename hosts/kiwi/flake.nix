{
  description = "Kiwi (iMac8,1) NixOS configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = { self, nixpkgs }: {
    nixosConfigurations.kiwi = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./nixos.nix
        ./hardware-configuration.nix
      ];
    };
  };
}
