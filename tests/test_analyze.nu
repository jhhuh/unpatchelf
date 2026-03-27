use std assert
use ../src/analyze.nu *

# --- Mode 1: analyze-binary ---
print "Testing analyze-binary..."

let bin_path = (which coreutils | get path | first)
let manifest = analyze-binary $bin_path

assert ($manifest.arch != null) "arch should not be null"
assert (($manifest.binaries | length) == 1) "should have exactly one binary entry"

let bin = $manifest.binaries | first
assert (($bin.needed | length) > 0) "needed should not be empty"
assert ($bin.interpreter | str contains "ld-linux") "interpreter should contain ld-linux"
assert ($bin.path == ($bin_path | path basename)) "path should be the basename"

print $"  analyze-binary: arch=($manifest.arch), needed=($bin.needed | length) libs, interp=($bin.interpreter) ... OK"

# --- Mode 2: analyze-derivation ---
print "Testing analyze-derivation..."

let hello_path = (^nix build "nixpkgs#hello" --no-link --print-out-paths | complete | get stdout | str trim)
let deriv = analyze-derivation $hello_path

assert equal $deriv.package.name "hello"
assert ($deriv.package.version != "0") "version should be parsed"
assert equal $deriv.package.store_path $hello_path
assert ($deriv.arch != null) "arch should not be null"
assert (($deriv.binaries | length) > 0) "should have at least one binary"
assert (($deriv.closure | length) > 0) "closure should not be empty"

print $"  analyze-derivation: package=($deriv.package.name)-($deriv.package.version), binaries=($deriv.binaries | length), closure=($deriv.closure | length) deps ... OK"

# Test --name/--version overrides
let deriv2 = analyze-derivation $hello_path --name "custom" --version "9.9.9"
assert equal $deriv2.package.name "custom"
assert equal $deriv2.package.version "9.9.9"
print "  analyze-derivation --name/--version overrides ... OK"

print "All analyze tests passed."
