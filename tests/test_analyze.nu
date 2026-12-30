use std assert
use support.nu *
use ../src/analyze.nu *
use ../src/manifest.nu *

let bin_path = $env.HELLO | path join bin hello
let manifest = analyze-input $bin_path
validate-manifest $manifest
assert equal $manifest.schema_version 1
assert ("package" not-in $manifest)
assert equal $manifest.binaries.0.path hello
assert equal $manifest.binaries.0.source $bin_path
# The pinned arm64 build also records its loader as a DT_NEEDED entry.
let expected = if $manifest.arch == aarch64 { [libc.so.6 ld-linux-aarch64.so.1] } else { [libc.so.6] }
assert equal $manifest.binaries.0.needed $expected
assert ($manifest.binaries.0.interpreter | str contains "ld-linux")
assert equal $manifest.binaries.0.glibc_version_needed "2.34"
let deriv = analyze-input $env.HELLO
validate-manifest $deriv
assert equal $deriv.package.name hello
assert ($deriv.package.version != "0")
assert equal $deriv.package.store_path $env.HELLO
assert equal $deriv.binaries.0.path bin/hello
assert equal $deriv.binaries.0.source $bin_path
assert equal $deriv.nix_store_refs []
assert ($deriv.closure | any {|c| 'libc.so.6' in $c.provides })
expect-error { validate-manifest ($manifest | reject schema_version) } "schema_version"
expect-error { validate-manifest ($manifest | update schema_version 99) } "schema_version"
expect-error { validate-manifest ($manifest | reject binaries.0.source) } "source"
expect-error { validate-manifest ($manifest | update binaries.0.path "../outside") } "safe relative"
expect-error { validate-manifest ($manifest | update binaries.0.needed 1) } "needed"
expect-error { validate-manifest $manifest --resolved } "resolution"
expect-error { validate-manifest ($manifest | update binaries []) } "Empty payload"
expect-error { analyze-input tests/fixtures/contents_sample.txt } "not an ELF"

with-workspace {|tmp|
    let path = $tmp | path join bin app
    mkdir ($path | path dirname)
    let bad = $tmp | path join bin broken
    0x[7f 45 4c 46 61] | save $bad
    expect-error { analyze-input $tmp } "readelf failed"
    rm $bad
    expect-error { analyze-input $tmp } "No ELF"
    ^cp $bin_path $path
    let custom = analyze-input $tmp --name custom --version "9.9.9"
    assert equal $custom.package.name "custom"
    assert equal $custom.package.version "9.9.9"
    # Change e_machine in a copy of the ELF header for architecture rejection.
    let other = if $manifest.arch == x86_64 { 0x[b7 00] } else { 0x[3e 00] }
    let bytes = open --raw $path
    for machine in [$other 0x[00 00]] {
        ($bytes | bytes at 0..17 | bytes add --end $machine | bytes add --end ($bytes | bytes at 20..)) | save -f $bad
        if $machine == $other {
            expect-error { analyze-input $tmp } "Mixed architectures"
        } else { expect-error { analyze-input $bad } "Unsupported ELF machine" }
    }
}
