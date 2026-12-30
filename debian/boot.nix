# A shared kernel and initramfs, made entirely from the locked Debian packages.
{ pkgs, archive }:
pkgs.runCommand "trixie-boot"
  {
    nativeBuildInputs = with pkgs; [
      dpkg
      cpio
      kmod
      xz
      gzip
    ];
  }
  ''
    dpkg-deb -x ${archive.kernel} kernel
    dpkg-deb -x ${archive.busybox} tools
    mkdir -p "$out" initrd/{bin,dev,proc,sys,ram,base,root,modules}
    cp kernel/boot/vmlinuz-* "$out/vmlinuz"
    cp tools/usr/bin/busybox initrd/bin/
    install -m755 ${./init} initrd/init
    ln -s usr/lib kernel/lib
    version=$(basename kernel/lib/modules/*)
    depmod -b "$PWD/kernel" "$version"
    for module in virtio_blk virtio_rng ext4 overlay squashfs autofs4 binfmt_misc; do
      modprobe -d "$PWD/kernel" -S "$version" --show-depends "$module"
    done | awk '$1 == "insmod" && !seen[$2]++ { print $2 }' | while read -r path; do
      file=$(basename "$path" .xz)
      xz -dc "$path" > "initrd/modules/$file"
      echo "$file" >> initrd/modules/load
    done
    cd initrd
    find . -exec touch -h -d @1 {} +
    find . -print0 | sort -z | cpio --null --create --format=newc --owner=0:0 --reproducible \
      | gzip -n > "$out/initrd"
  ''
