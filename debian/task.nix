# Isolated Debian package configuration is used only for a source build or
# lifecycle comparison. No maintainer script runs during package import.
{
  pkgs,
  boot,
  archive,
}:
{
  name,
  pool,
  inputs,
  script,
  extra ? "",
  timeout ? 5400,
}:
let
  builder =
    pkgs.runCommand "trixie-task.squashfs"
      {
        nativeBuildInputs = with pkgs; [
          dpkg
          squashfsTools
        ];
      }
      ''
        set -euo pipefail
        mkdir -p root/{pool,inputs,lab}
        for file in ${pool}/*.deb; do
          dpkg-deb --fsys-tarfile "$file" | tar -x --no-same-permissions --no-same-owner -C root
          cp -L "$file" root/pool/
        done
        cp -Lr ${inputs}/. root/inputs/
        dpkg-deb -x ${archive.busybox} busybox
        cp busybox/usr/bin/busybox root/lab/
        install -m755 ${./bootstrap.sh} root/lab/start
        mksquashfs root "$out" -all-root -noappend -no-progress -no-xattrs -processors 2 \
          -comp zstd -Xcompression-level 3
      '';
in
pkgs.runCommand name
  {
    nativeBuildInputs = with pkgs; [
      qemu_kvm
      e2fsprogs
      dpkg
    ];
  }
  ''
    set -euo pipefail
    source ${./vm.sh}
    truncate -s 64M result.ext4
    mkdir seed
    cp ${script} seed/task
    mkfs.ext4 -q -F -d seed result.ext4
    run_vm ${boot} ${builder} "$PWD/result.ext4" ${toString timeout} | tee boot.log
    grep -q '^DEBIAN-LAB task passed' boot.log
    debugfs -R "dump /result $out" result.ext4
    test -s "$out"
    ${extra}
  ''
