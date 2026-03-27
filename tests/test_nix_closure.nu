use std assert
use ../src/nix-closure.nu *

# Test parse-store-path
print "Testing parse-store-path..."

let r1 = (parse-store-path "/nix/store/abc12345678901234567890123456789-ripgrep-14.1.0")
assert equal $r1.name "ripgrep"
assert equal $r1.version "14.1.0"

let r2 = (parse-store-path "/nix/store/abc12345678901234567890123456789-xorg-libX11-1.8.7")
assert equal $r2.name "xorg-libX11"
assert equal $r2.version "1.8.7"

# Note: glibc-2.38-27 is ambiguous — "last hyphen-before-digit" gives name=glibc-2.38, version=27
# This is a known limitation; --name/--version overrides exist for edge cases
let r3 = (parse-store-path "/nix/store/abc12345678901234567890123456789-glibc-2.38-27")
assert equal $r3.name "glibc-2.38"
assert equal $r3.version "27"

let r4 = (parse-store-path "/nix/store/abc12345678901234567890123456789-some-lib")
assert equal $r4.name "some-lib"
assert equal $r4.version "0"

print "  parse-store-path: all tests passed"

# Test get-closure on a real Nix package
print "Testing get-closure..."

let bin_path = (which coreutils | get path | first)
# Walk up to find the store path (e.g. /nix/store/<hash>-coreutils-9.x)
let store_path = ($bin_path | parse --regex '(/nix/store/[^/]+)' | get capture0 | first)
let closure = (get-closure $store_path)
assert (($closure | length) > 0) "closure should not be empty"
# The store path itself should be in its own closure
assert ($closure | any { |p| $p == $store_path }) "store path should be in its own closure"

print $"  get-closure: passed \(($closure | length) paths in closure\)"

# Test find-elf-files on a real store path
print "Testing find-elf-files..."

let elf_files = (find-elf-files $store_path)
assert (($elf_files | length) > 0) "should find at least one ELF file"
# coreutils binary should be among the ELF files
assert ($elf_files | any { |f| ($f | str ends-with "/coreutils") }) "coreutils binary should be an ELF file"

print $"  find-elf-files: passed \(($elf_files | length) ELF files found\)"

print "All tests passed!"
