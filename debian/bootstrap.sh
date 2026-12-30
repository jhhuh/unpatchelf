#!/bin/sh
# PID 1 in a throwaway, networkless Debian guest. Only /persist is
# exported by the runner. Neither the guest nor dpkg sees a host directory.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root TERM=dumb LC_ALL=C
export DEBIAN_FRONTEND=noninteractive
trap 'echo "DEBIAN-LAB task failed"; sync; /lab/busybox poweroff -f' EXIT
echo "Booted Debian task guest on $(uname -r)"
mkdir -p /tmp /var/tmp /root /run /var/log /dev/pts /dev/shm /var/lib/dpkg/updates /var/lib/dpkg/info
chmod 1777 /tmp /var/tmp /dev/shm
/lab/busybox mount -t devpts devpts /dev/pts
/lab/busybox mount -t tmpfs -o mode=1777 tmpfs /dev/shm
cp /usr/share/base-passwd/passwd.master /etc/passwd
cp /usr/share/base-passwd/group.master /etc/group
echo '127.0.0.1 localhost debian-build' > /etc/hosts
hostname debian-build
ln -sf mawk /usr/bin/awk
printf '#!/bin/sh\nexit 101\n' >/usr/sbin/policy-rc.d
chmod 755 /usr/sbin/policy-rc.d
touch /var/lib/dpkg/status
# The unpacked essential tools bootstrap dpkg. Resolve pre-dependency
# cycles only during unpack, then require full configuration and a clean audit.
dpkg --force-depends --force-confold --unpack /pool/*.deb >/tmp/unpack.log 2>&1 ||
    { tail -100 /tmp/unpack.log; exit 1; }
dpkg --configure -a >/tmp/configure.log 2>&1 ||
    { tail -100 /tmp/configure.log; exit 1; }
dpkg --audit > /tmp/audit
if test -s /tmp/audit; then cat /tmp/audit; exit 1; fi

/bin/sh /persist/task
sync
echo 'DEBIAN-LAB task passed'
trap - EXIT
/lab/busybox poweroff -f
