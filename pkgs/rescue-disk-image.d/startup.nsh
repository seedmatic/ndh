echo -off
# nerd rescue disk: drop into the EFI shell so the operator can launch the UKI
# manually with the diagnostic parameters they need.
#
# The UKI carries its own command line; arguments passed on the shell line
# REPLACE it, so include the netconsole params to keep the UDP stream:
#
#   fs0:
#   nixos-netboot.efi console=tty0 earlyprintk=efi debug rd.debug rd.systemd.debug_shell ignore_loglevel loglevel=8 netconsole=6666@172.32.0.10/eth0,6666@172.32.0.1/ff:ff:ff:ff:ff:ff
#   (example IPs: kiwi + bioskop, catalog.netplan netbootLink segment)
#
# (without arguments the UKI uses its embedded command line, which already
#  includes the built-in netconsole stream.)
echo "nerd rescue: EFI shell ready."
echo "Launch the UKI manually, e.g.:"
echo "  fs0:"
echo "  nixos-netboot.efi"
echo "Or with debug params (replaces the embedded cmdline):"
echo "  nixos-netboot.efi console=tty0 earlyprintk=efi debug rd.debug rd.systemd.debug_shell ignore_loglevel loglevel=8 netconsole=6666@172.32.0.10/eth0,6666@172.32.0.1/ff:ff:ff:ff:ff:ff"
:done
