# Run three independent boots on the same private ext4 volume.
# The immutable system images and the kernel are read-only Nix outputs.
usage="Usage: debian-rollback [--tcg]"
acceleration=auto
case "$*" in
    "") ;;
    --tcg) acceleration=tcg ;;
    --help|-h) echo "$usage"; exit 0 ;;
    *) echo "$usage" >&2; exit 2 ;;
esac
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
disk="$work/state.ext4"
truncate -s 96M "$disk"
mkfs.ext4 -F -q "$disk"
jq -er '.pam_sha256 | to_entries | sort_by(.key) | .[] | "\(.value)  \(.key)"' \
    "$DEBIAN_SYSTEM/lifecycle.json" > "$work/reference.pam"

boot_generation() {
    local step=$1 image=$2 initial=$3 expected=$4 log="$work/$1.log"
    echo "Booting $step"
    if ! run_vm "$DEBIAN_SYSTEM/boot" "$DEBIAN_SYSTEM/$image" "$disk" 240 "$acceleration" >"$log" 2>&1; then
        tail -60 "$log" >&2
        return 1
    fi
    tr -d '\r' <"$log" | sed -n 's/^.*DEBIAN-LAB /DEBIAN-LAB /p' > "$work/$step"
    if ! grep -Fxq "DEBIAN-LAB $initial" "$work/$step" ||
       ! grep -Fxq "DEBIAN-LAB authenticated ${expected%% *}" "$work/$step" ||
       ! grep -Fxq "DEBIAN-LAB passed $expected" "$work/$step" ||
       grep -Eq '(DEBIAN-LAB .*failed|Kernel panic|Failed unmounting)' "$log"; then
        tail -60 "$log" >&2
        return 1
    fi
    grep '^DEBIAN-LAB identity SHA256:' "$work/$step" > "$work/$step.identity"
    grep '^DEBIAN-LAB daemon /nix/store/' "$work/$step" > "$work/$step.daemon"
    sed -n 's/^DEBIAN-LAB pam //p' "$work/$step" > "$work/$step.pam"
    diff -u "$work/reference.pam" "$work/$step.pam"
    if grep -q 'CPA detected W\^X violation' "$log"; then
        echo "Guest kernel emitted a W^X warning during boot. See docs/debian-system.md." >&2
    fi
    echo "$step passed with $expected and an authenticated SSH session"
}

boot_generation A image-a "first boot" "service INFO"
boot_generation B image-b "existing state" "socket VERBOSE"
boot_generation rollback image-a "existing state" "service INFO"
cmp "$work/A.identity" "$work/B.identity"
cmp "$work/A.identity" "$work/rollback.identity"
cmp "$work/A.daemon" "$work/rollback.daemon"
if cmp -s "$work/A.daemon" "$work/B.daemon"; then
    echo "The source rebuild was never selected" >&2
    exit 1
fi
echo "Passed A -> B -> A with the same SSH host key, machine ID, state marker and local configuration."
