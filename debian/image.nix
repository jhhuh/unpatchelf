# The boot disk carries actual Nix store paths, their closure registration
# and a conventional Debian view. The persistent disk is made at run time.
{ pkgs, archive }:
generation:
let
  closure = pkgs.closureInfo { rootPaths = [ generation ]; };
in
pkgs.runCommand "trixie-${generation.name}.squashfs"
  {
    nativeBuildInputs = with pkgs; [
      python3
      dpkg
      squashfsTools
    ];
  }
  ''
    mkdir -p root/{nix/store/.links,nix/var,lab,dev,proc,sys,run,persist,root,tmp,var}
    python3 ${./realize.py} ${generation}/plan.json root

    while IFS= read -r object; do
      cp -a --no-preserve=ownership "$object" root/nix/store/
    done < ${closure}/store-paths
    cp ${closure}/registration root/lab/
    ln -s ${generation} root/lab/current
    install -m755 ${./start.sh} root/lab/start
    cp ${./state.py} root/lab/state.py
    cp ${./verify.sh} root/lab/verify
    dpkg-deb -x ${archive.busybox} tools
    cp tools/usr/bin/busybox root/lab/
    units=root/etc/systemd/system
    mkdir -p "$units/multi-user.target.wants" root/etc/systemd/system-preset
    cp ${./verify.service} "$units/debian-lab.service"
    ln -s ../debian-lab.service "$units/multi-user.target.wants/debian-lab.service"
    echo 'ignore *' > root/etc/systemd/system-preset/00-lab.preset
    mksquashfs root "$out" -all-root -noappend -no-progress -no-xattrs -processors 2 \
      -comp zstd -Xcompression-level 3
  ''
