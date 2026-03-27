#!/usr/bin/env nu
# End-to-end integration test: analyze → resolve → build

use std assert
use ../src/analyze.nu *
use ../src/resolve.nu *
use ../src/build.nu *
use ../src/contents.nu *
use ../src/arch.nu *

print "=== Integration Test: hello package → .deb ==="

# Step 1: Build hello from nixpkgs
print "Building nixpkgs#hello..."
let hello_path = (^nix build "nixpkgs#hello" --no-link --print-out-paths | str trim)
print $"  hello at: ($hello_path)"

# Step 2: Analyze
print "Phase 1: Analyzing..."
let manifest = (analyze-derivation $hello_path)
assert equal $manifest.package.name "hello"
assert ($manifest.binaries | is-not-empty)
assert ($manifest.closure | is-not-empty)
print $"  name=($manifest.package.name), binaries=($manifest.binaries | length), closure=($manifest.closure | length)"

# Step 3: Resolve against test fixtures
print "Phase 2: Resolving (with test fixtures)..."
let contents = (open tests/fixtures/contents_sample.txt | parse-contents)
let packages = (open tests/fixtures/packages_sample.txt | parse-packages)
let resolved = (resolve-manifest $manifest $contents $packages "bookworm" --ignore-nix-refs)
assert equal $resolved.resolution.target "bookworm"
assert ($resolved.resolution.depends | is-not-empty)
print $"  depends: ($resolved.resolution.depends)"

# Step 4: Build .deb
print "Phase 3: Building .deb..."
# Use fixed path to avoid mktemp issues
let deb_path = "/tmp/unpatchelf-integration-test.deb"
let result = (build-deb $resolved --output $deb_path)
assert ($deb_path | path exists) "deb file should exist"

# Verify .deb structure using ar
let ar_output = (^ar t $deb_path | str trim)
assert ($ar_output | str contains "debian-binary")
assert ($ar_output | str contains "control.tar.gz")
assert ($ar_output | str contains "data.tar.gz")
print "  .deb structure OK"

# Extract and verify contents using bash to avoid Nushell tar issues
let check_dir = "/tmp/unpatchelf-integration-check"
^bash -c $"rm -rf '($check_dir)' && mkdir -p '($check_dir)' && cd '($check_dir)' && ar x '($deb_path)' && tar xzf control.tar.gz && tar xzf data.tar.gz"

# Verify control file
let control = (open $"($check_dir)/control")
assert ($control | str contains "Package: hello") "control should have package name"
assert ($control | str contains "Depends:") "control should have depends"
print $"  control file OK"

# Verify hello binary exists
assert ($"($check_dir)/usr/bin/hello" | path exists) "hello binary should be in usr/bin/"
print "  usr/bin/hello present"

# Verify interpreter was patched
let patched_interp = (^readelf -l $"($check_dir)/usr/bin/hello" | lines | where { |l| $l | str contains "Requesting program interpreter:" } | first)
assert (not ($patched_interp | str contains "/nix/store")) "interpreter should not contain /nix/store"
assert ($patched_interp | str contains "/lib64/ld-linux") "interpreter should be FHS path"
print $"  interpreter patched: ($patched_interp | str trim)"

# Clean up
^bash -c $"rm -rf '($check_dir)' '($deb_path)'"

print ""
print "=== All integration tests passed! ==="
