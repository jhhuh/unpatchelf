use std assert
use ../src/build.nu *

# --- generate-control tests ---
let ctrl = generate-control "mypackage" "1.2.3" "amd64" ["libc6 (>= 2.35)", "libssl3"] "A test package"
assert ($ctrl | str contains "Package: mypackage")
assert ($ctrl | str contains "Version: 1.2.3")
assert ($ctrl | str contains "Architecture: amd64")
assert ($ctrl | str contains "Depends: libc6 (>= 2.35), libssl3")
assert ($ctrl | str contains "Description: A test package")
print "generate-control tests passed!"

# --- build-deb test with real binary ---
let bin_path = (which cat | get path | first)
let tmp_dir = (^mktemp -d | str trim)
let tmp_binary = $"($tmp_dir)/cat"
^cp $bin_path $tmp_binary

# Read interpreter from the real binary for the test manifest
let interp = (^patchelf --print-interpreter $tmp_binary | str trim)
let rpath_raw = try { ^patchelf --print-rpath $tmp_binary | str trim } catch { "" }
let rpath_list = if ($rpath_raw | is-empty) { [] } else { $rpath_raw | split row ":" }

let resolved = {
    arch: "x86_64",
    binaries: [{
        path: $tmp_binary,
        interpreter: $interp,
        needed: ["libc.so.6"],
        rpath: $rpath_list,
        glibc_version_needed: "2.35",
        other_version_reqs: []
    }],
    resolution: {
        target: "bookworm",
        target_glibc_version: "2.36",
        interpreter: "/lib64/ld-linux-x86-64.so.2",
        rpath: ["/usr/lib/x86_64-linux-gnu", "/usr/lib"],
        depends: ["libc6 (>= 2.35)"],
        closure_mapping: []
    }
}

let output_path = $"($tmp_dir)/test.deb"
let result = build-deb $resolved --name "test" --version "1.0" --output $output_path

assert equal $result $output_path
assert ($output_path | path exists) "deb file should exist"

# Verify ar contents
let ar_output = ^ar t $output_path
let ar_lines = ($ar_output | lines)
assert equal ($ar_lines | get 0) "debian-binary"
assert equal ($ar_lines | get 1) "control.tar.gz"
assert equal ($ar_lines | get 2) "data.tar.gz"

# Clean up
rm -rf $tmp_dir

print "build-deb tests passed!"
print "All build tests passed!"
