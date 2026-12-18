echo -off
for %v in fs0 fs1 fs2 fs3 fs4 fs5 fs6 fs7
  if exist %v:\nixos-netboot.efi then
    %v:
    echo "nerd rescue: launching nixos-netboot.efi"
    nixos-netboot.efi
    echo "nerd rescue: the image returned to the shell"
    goto done
  endif
endfor
echo "nerd rescue: nixos-netboot.efi not found on fs0..fs7"
:done
