{ config, ... }:
{
  boot.initrd.network.enable = true;
  boot.initrd.network.ssh = {
    enable = true;
    port = 22;
    ignoreEmptyHostKeys = true;
    extraConfig = "HostKey /run/netboot-ssh/ssh_host_ed25519_key";
  };
  boot.initrd.systemd.extraBin.ssh-keygen = "${config.programs.ssh.package}/bin/ssh-keygen";
  boot.initrd.systemd.services.sshd = {
    preStart = ''
      if [ ! -e /run/netboot-ssh/ssh_host_ed25519_key ]; then
        ${config.programs.ssh.package}/bin/ssh-keygen -q -t ed25519 -N "" \
          -f /run/netboot-ssh/ssh_host_ed25519_key
      fi
    '';
    serviceConfig = {
      RuntimeDirectory = "netboot-ssh";
      RuntimeDirectoryMode = "0700";
      RuntimeDirectoryPreserve = "restart";
    };
  };
}
