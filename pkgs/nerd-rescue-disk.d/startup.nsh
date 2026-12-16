echo -off
# Runs by itself when the EFI shell starts; no typing needed (the shell's keyboard is US).
# The UKI carries its own command line: do NOT pass arguments to it, they would replace it.
for %v in fs0 fs1 fs2 fs3 fs4 fs5 fs6 fs7
  if exist %v:\nixos-netboot.efi then
    %v:
    echo "nerd rescue: recording firmware state in %v:\log"
    mkdir log
    ver > log\ver.txt
    map -r > log\map.txt
    memmap > log\memmap.txt
    pci > log\pci.txt
    dmpstore -all > log\nvram-before.txt
    echo "nerd rescue: starting nixos-netboot.efi"
    nixos-netboot.efi
    echo "nerd rescue: the image returned to the shell"
    goto done
  endif
endfor
echo "nerd rescue: nixos-netboot.efi not found on fs0..fs7"
:done
