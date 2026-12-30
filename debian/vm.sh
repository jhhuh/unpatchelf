# Source in the VM runner and the isolated source builder.
run_vm() {
    local boot=$1 system=$2 state=$3 seconds=$4
    local accel=tcg cpu=max
    if [[ ${5:-auto} == auto && -r /dev/kvm && -w /dev/kvm ]]; then accel=kvm; cpu=host; fi
    timeout --kill-after=10 "$seconds" qemu-system-x86_64 \
        -nodefaults -no-user-config -no-reboot -display none -monitor none \
        -serial stdio -nic none -accel "$accel" -cpu "$cpu" -smp 2 -m 2048 \
        -device virtio-rng-pci \
        -kernel "$boot/vmlinuz" -initrd "$boot/initrd" \
        -append 'console=ttyS0 panic=1 quiet systemd.show_status=error systemd.unit=multi-user.target' \
        -drive "file=$system,format=raw,if=virtio,readonly=on" \
        -drive "file=$state,format=raw,if=virtio" </dev/null
}
