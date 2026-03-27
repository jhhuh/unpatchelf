use std assert

use ../src/elf.nu *

# Test parse-elf-headers
let headers = open tests/fixtures/readelf_headers.txt | parse-elf-headers
assert (($headers.machine | str length) > 0) "machine field should be non-empty"
print $"  parse-elf-headers: machine = ($headers.machine) ... OK"

# Test parse-elf-dynamic
let dynamic = open tests/fixtures/readelf_dynamic.txt | parse-elf-dynamic
assert ("libc.so.6" in $dynamic.needed) "needed should contain libc.so.6"
assert (($dynamic.rpath | length) >= 0) "rpath should be a list"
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

print "All ELF parsing tests passed."
