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

use support.nu *
let closure = get-closure $env.HELLO
assert ($env.HELLO in $closure)
assert (($closure | length) > 1)
assert equal (find-elf-files $env.HELLO) [($env.HELLO | path join bin hello)]

with-workspace {|tmp|
    let ref = "/nix/store/abc12345678901234567890123456789-bash-5.2"
    $"#!($ref)/bin/bash\nexec ($ref)/bin/bash" | save ($tmp | path join wrapper)
    0x[00 ff] | bytes add --end ($ref | into binary) | save ($tmp | path join data)
    "" | save ($tmp | path join empty)
    ^cp ($env.HELLO | path join bin hello) ($tmp | path join hello)
    assert equal (find-nix-store-refs $tmp) [{file: data, refs: [$ref]} {file: wrapper, refs: [$ref]}]
}
