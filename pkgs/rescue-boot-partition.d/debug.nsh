# Launch the UKI and drop to an emergency shell in stage 1 (initrd) on the console.
# The UKI carries its own cmdline; passing args REPLACES it, so include everything needed here.
for %v in fs0 fs1 fs2 fs3 fs4 fs5 fs6 fs7
  if exist %v:\nixos-netboot.efi then
    %v:
    echo "nerd rescue: launching nixos-netboot.efi (initrd emergency)"
    nixos-netboot.efi console=tty0 console=ttyS0,115200 earlyprintk=efi,keep debug ignore_loglevel loglevel=8 rd.shell rd.debug rd.systemd.debug_shell rd.systemd.unit=emergency.target boot.shell_on_fail netconsole=6666@172.32.0.10/eth0,6666@172.32.0.1/ff:ff:ff:ff:ff:ff
    echo "nerd rescue: the image returned to the shell"
    goto done
  endif
endfor
echo "nerd rescue: nixos-netboot.efi not found on fs0..fs7"
:done
