use std assert

use ../src/elf.nu *

# Test parse-elf-headers
let headers = open tests/fixtures/readelf_headers.txt | parse-elf-headers
assert (($headers.machine | str length) > 0) "machine field should be non-empty"
print $"  parse-elf-headers: machine = ($headers.machine) ... OK"

# Test parse-elf-dynamic
let dynamic = open tests/fixtures/readelf_dynamic.txt | parse-elf-dynamic
assert ("libc.so.6" in $dynamic.needed) "needed should contain libc.so.6"
assert (($dynamic.rpath | length) == 4) "rpath should contain four paths"
print $"  parse-elf-dynamic: needed = ($dynamic.needed), rpath count = ($dynamic.rpath | length) ... OK"

# Test parse-elf-interp
let interp = open tests/fixtures/readelf_segments.txt | parse-elf-interp
assert ($interp | str contains "ld-linux") "interp should contain ld-linux"
print $"  parse-elf-interp: interp = ($interp) ... OK"

# Test parse-elf-verneed
let verneed = open tests/fixtures/readelf_version.txt | parse-elf-verneed
assert ($verneed.glibc_version_needed != null) "glibc_version_needed should not be null"

assert ($verneed.glibc_version_needed | str starts-with "2.") "glibc version should start with 2."
assert (($verneed.other_version_reqs | length) > 0) "should have non-GLIBC version reqs"
print $"  parse-elf-verneed: glibc = ($verneed.glibc_version_needed), other = ($verneed.other_version_reqs) ... OK"


use support.nu *
use ../src/nix-closure.nu provided-sonames
assert equal $verneed.glibc_version_needed '2.42'
assert equal ('Version needs section
Name: GLIBC_2.9
Name: GLIBC_2.10
Name: GLIBC_PRIVATE' | parse-elf-verneed) {glibc_version_needed: "2.10", other_version_reqs: [GLIBC_PRIVATE]}
assert equal ("no interpreter" | parse-elf-interp) null
with-workspace {|tmp|
    let obj = $tmp | path join libexample.so
    "int example(void) { return 1; }" | ^cc -x c - -shared -nostdlib -fPIC -o $obj
    let lib = analyze-elf $obj
    assert equal $lib.interpreter null
    assert equal $lib.soname null
    assert equal $lib.glibc_version_needed null
    assert equal (provided-sonames $tmp) [libexample.so]
    ^patchelf --set-soname libnamed.so.1 $obj
    assert equal (provided-sonames $tmp) [libnamed.so.1]
    let static = $tmp | path join static
    "void _start(void) { for (;;) {} }" | ^cc -x c - -static -nostdlib -o $static
    let info = analyze-elf $static
    assert equal $info.interpreter null
    assert equal $info.needed []
    assert equal $info.elf_type EXEC
}
