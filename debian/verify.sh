#!/bin/sh
# Invoked by Debian systemd in a VM with only the loopback interface.
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin LC_ALL=C
trap 'echo "DEBIAN-LAB runtime check failed"; systemctl --failed --no-pager; journalctl -u ssh.service -u sshd-keygen.service --no-pager -n 12' EXIT
test "$(cat /proc/1/comm)" = systemd
# A quiet console can hide the module-loader warning on some KVM hosts.
# Forward its presence to the runner without copying kernel addresses.
dmesg > /run/boot-messages
if grep -qF 'CPA detected W^X violation' /run/boot-messages; then
    echo 'DEBIAN-LAB warning CPA detected W^X violation'
fi
rm /run/boot-messages
test "$(findmnt -n -o FSTYPE -T /nix/store)" = squashfs
test "$(ip -o link show | wc -l)" = 1
failed_units=$(systemctl --failed --plain --no-legend)
test -z "$failed_units"
# Keep these separate. A test before the last && is exempt from errexit.
test -d /etc/ssh
test ! -L /etc/ssh
test -w /etc/ssh
test "$(findmnt -n -o FSTYPE -T /etc/ssh)" = ext4
test -s /etc/machine-id
for type in ecdsa ed25519 rsa; do
    key="/etc/ssh/ssh_host_${type}_key"
    test "$(stat -c %a "$key")" = 600
    test ! -L "$key"
    test -s "$key.pub"
done
sha256sum /etc/ssh/ssh_host_*_key.pub > /run/host-keys
identities=$(sha256sum /run/host-keys)
identities=${identities%% *}
test -f /usr/lib/sysusers.d/openssh-server.conf
test -f /usr/lib/tmpfiles.d/openssh-server.conf
getent passwd sshd
cmp /usr/share/openssh/sshd_config /etc/ssh/sshd_config

if ! test -e /persist/machine-id; then
    cp /etc/machine-id /persist/machine-id
    cat /proc/sys/kernel/random/uuid > /var/lib/debian-lab/marker
    echo '# local configuration' > /etc/ssh/sshd_config.d/90-local.conf
    echo 'DEBIAN-LAB first boot'
else
    cmp /etc/machine-id /persist/machine-id
    echo 'DEBIAN-LAB existing state'
fi
grep -Fx '# local configuration' /etc/ssh/sshd_config.d/90-local.conf
test -s /var/lib/debian-lab/marker
generation=$(readlink /nix/var/nix/profiles/system)
test "$generation" = "$(readlink /lab/current)"
nix-store -qR "$generation" > /run/closure
for file in /usr/sbin/sshd /usr/lib/systemd/system/ssh.service \
            /etc/ssh/sshd_config /usr/lib/sysusers.d/openssh-server.conf; do
    object=$(readlink -f "$file" | cut -d/ -f1-4)
    grep -Fx "$object" /run/closure
    nix-store --verify-path "$object"
done

unit_state() {
    state=$(systemctl is-enabled "$1" 2>/dev/null || true)
    test "$state" = "$2" || { echo "$1 is $state, expected $2"; exit 1; }
}
mode=$(cat /lab/current/activation)
if [ "$mode" = service ]; then
    unit_state ssh.service enabled
    unit_state ssh.socket disabled
    systemctl is-active --quiet ssh.service
    test -L /etc/systemd/system/sshd.service
    test ! -e /etc/ssh/sshd_config.d/60-generation.conf
    test ! -L /etc/ssh/sshd_config.d/60-generation.conf
    level=INFO
else
    test "$mode" = socket
    unit_state ssh.service disabled
    unit_state ssh.socket enabled
    systemctl is-active --quiet ssh.socket
    if systemctl is-active --quiet ssh.service; then echo "Unexpected direct activation"; exit 1; fi
    test -L /etc/ssh/sshd_config.d/60-generation.conf
    level=VERBOSE
fi
# In socket mode, prove that the first connection starts the real daemon.
ip link set lo up
ssh-keyscan -T 8 -t ed25519 127.0.0.1 > /run/peer
systemctl is-active --quiet ssh.service
pid=$(systemctl show --property=MainPID --value ssh.service)
daemon=$(readlink -f /usr/sbin/sshd)
test "$(readlink /proc/"$pid"/exe)" = "$daemon"
test -d /run/sshd
/usr/sbin/sshd -t
/usr/sbin/sshd -T > /run/sshd-effective
grep -Fx "loglevel $level" /run/sshd-effective
grep -Fx "usepam yes" /run/sshd-effective
sha256sum /etc/pam.d/common-* > /run/pam.sha256
sed 's/^/DEBIAN-LAB pam /' /run/pam.sha256
host=$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub)
peer=$(ssh-keygen -lf /run/peer)
host=$(printf '%s\n' "$host" | cut -d' ' -f2)
test "$host" = "$(printf '%s\n' "$peer" | cut -d' ' -f2)"

# All login material is ephemeral. Use the verified host key and Debian's
# PAM stack, with no password, agent, root login or host input.
useradd -M -U -d /run/labuser -s /bin/sh labuser
install -d -m700 -o labuser -g labuser /run/labuser /run/labuser/.ssh
ssh-keygen -q -t ed25519 -N '' -f /run/guest-key
install -m600 -o labuser -g labuser /run/guest-key.pub /run/labuser/.ssh/authorized_keys
session=$(ssh -F /dev/null -i /run/guest-key -o IdentitiesOnly=yes -o BatchMode=yes \
    -o HostKeyAlgorithms=ssh-ed25519 -o UserKnownHostsFile=/run/peer \
    -o StrictHostKeyChecking=yes -o ConnectTimeout=8 labuser@127.0.0.1 \
    'id -un && id -u && cat /lab/current/activation')
test "$(id -u labuser)" -ne 0
test "$session" = "$(printf 'labuser\n%s\n%s' "$(id -u labuser)" "$mode")"
echo "DEBIAN-LAB authenticated $mode"
printf 'DEBIAN-LAB identity %s %s %s %s\n' "$host" "$identities" "$(cat /etc/machine-id)" "$(cat /var/lib/debian-lab/marker)"
digest=$(sha256sum "$daemon")
printf 'DEBIAN-LAB daemon %s %s\n' "$daemon" "${digest%% *}"
printf 'DEBIAN-LAB passed %s %s\n' "$mode" "$level"
sync
trap - EXIT
