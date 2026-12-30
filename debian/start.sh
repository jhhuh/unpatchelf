#!/bin/sh
# PID 1, before Debian systemd. Only selected writable trees get fresh overlays.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root LC_ALL=C
trap 'echo "DEBIAN-LAB activation failed"; sync; /lab/busybox poweroff -f' EXIT
echo "Activating $(readlink /lab/current) with Debian $(cat /etc/debian_version)"
mkdir -p /tmp /var/tmp /var/lib/debian-lab /persist/data /root /dev/pts /dev/shm
chmod 1777 /tmp /var/tmp
cp /usr/share/base-passwd/passwd.master /etc/passwd
cp /usr/share/base-passwd/group.master /etc/group
cp /usr/share/libc-bin/nsswitch.conf /etc/nsswitch.conf
printf '127.0.0.1 localhost debian-lab\n::1 localhost\n' >/etc/hosts
echo debian-lab >/etc/hostname
touch /etc/fstab
ldconfig -X
# libpam-runtime normally runs this helper at install time. Generate the
# common stacks from the selected Debian profiles in the fresh /etc overlay.
for file in /etc/pam.d/common-*; do
    if [ -e "$file" ] || [ -L "$file" ]; then
        echo "Refusing to replace existing PAM policy $file" >&2
        exit 1
    fi
done
DEBIAN_FRONTEND=noninteractive pam-auth-update --package --force
for name in auth account session session-noninteractive password; do
    test -s "/etc/pam.d/common-$name"
done
python3 -B /lab/state.py /persist /lab/current/plan.json
mount --bind /persist/ssh /etc/ssh
mount --bind /persist/data /var/lib/debian-lab
if [ -e /persist/machine-id ]; then
    cp /persist/machine-id /etc/machine-id
fi

# Register the exact Nix closure present on this disk. Give the generation
# a GC root, including providers used only through literal Debian paths.
mkdir -p /nix/var/nix/profiles /nix/var/nix/gcroots /etc/nix
printf 'max-jobs = 0\nbuild-users-group =\nsubstituters =\nextra-experimental-features = read-only-local-store\n' >/etc/nix/nix.conf
# --load-db writes only metadata, but a writable LocalStore also attempts
# to remount its payload tree. Give that one command a scratch physical
# directory, keep the logical paths, then seal the finished database.
nix-store --store 'local?real=/tmp/register' --load-db </lab/registration
rm -rf /tmp/register
mount --bind /nix/var/nix/db /nix/var/nix/db
mount -o remount,bind,ro /nix/var/nix/db
echo 'store = local?read-only=true' >>/etc/nix/nix.conf
ln -s "$(readlink /lab/current)" /nix/var/nix/profiles/system
ln -s /nix/var/nix/profiles/system /nix/var/nix/gcroots/debian-system
echo 'Starting Debian systemd'
exec /sbin/init
