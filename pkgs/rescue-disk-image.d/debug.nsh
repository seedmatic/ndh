echo -off
# Launch the NetBoot UKI with full debug output.
# The UKI carries its own cmdline; passing args REPLACES it, so include netconsole here.
for %v in fs0 fs1 fs2 fs3 fs4 fs5 fs6 fs7
  if exist %v:\nixos-netboot.efi then
    %v:
    echo "nerd rescue: launching nixos-netboot.efi (debug)"
    nixos-netboot.efi console=tty0 earlyprintk=efi debug rd.debug rd.systemd.debug_shell ignore_loglevel loglevel=8 netconsole=6666@172.32.0.10/eth0,6666@172.32.0.1/ff:ff:ff:ff:ff:ff
    echo "nerd rescue: the image returned to the shell"
    goto done
  endif
endfor
echo "nerd rescue: nixos-netboot.efi not found on fs0..fs7"
:done
