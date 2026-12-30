use std assert
use ../src/arch.nu *

# interpreter-path tests
assert equal (interpreter-path x86_64) "/lib64/ld-linux-x86-64.so.2"
assert equal (interpreter-path aarch64) "/lib/ld-linux-aarch64.so.1"

# multiarch-tuple tests
assert equal (multiarch-tuple x86_64) "x86_64-linux-gnu"
assert equal (multiarch-tuple aarch64) "aarch64-linux-gnu"

# readelf-machine-to-arch tests
assert equal (readelf-machine-to-arch "Advanced Micro Devices X86-64") "x86_64"
assert equal (readelf-machine-to-arch "AArch64") "aarch64"

# deb-arch tests
assert equal (deb-arch x86_64) "amd64"
assert equal (deb-arch aarch64) "arm64"

print "All arch tests passed!"

use support.nu *
expect-error { deb-arch riscv64 } "Unsupported architecture"
expect-error { readelf-machine-to-arch "Intel 80386" } "Unsupported ELF machine"
