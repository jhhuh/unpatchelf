use std assert
use support.nu *
use ../src/analyze.nu *
use ../src/resolve.nu *
use ../src/contents.nu *
use ../src/build.nu generate-control

assert (version-gt "2.10" "2.9")
assert (version-gt "2.36.1" "2.36")
assert (version-gt "3.0" "2.99")
assert (not (version-gt "2.35" "2.36"))
assert (not (version-gt "2.36" "2.36.0"))

let contents = open tests/fixtures/contents_sample.txt | parse-contents
let packages = open tests/fixtures/packages_sample.txt | parse-packages
let file = (analyze-input ($env.HELLO | path join bin hello)).binaries.0
let manifest = {
    schema_version: 1
    arch: x86_64
    package: {store_path: /example, name: example, version: "1"}
    nix_store_refs: []
    closure: [{store_path: /example/libc, provides: [libc.so.6 libssl.so.3]}]
    binaries: [
        ($file | merge {path: bin/abc, source: /example/bin/abc, needed: [libc.so.6], glibc_version_needed: "2.9"})
        ($file | merge {path: bin/def, source: /example/bin/def, needed: [libgcc_s.so.1], glibc_version_needed: "2.35"})
    ]
}
let result = (resolve-manifest $manifest $contents $packages bookworm).resolution
assert equal $result.target bookworm
assert equal $result.target_glibc_version "2.36"
assert equal $result.interpreter "/lib64/ld-linux-x86-64.so.2"
assert equal $result.rpath ["/usr/lib/x86_64-linux-gnu", "/usr/lib"]
assert equal $result.depends ["libc6 (>= 2.35)" "libgcc-s1"]
assert equal $result.closure_mapping [{nix: /example/libc, deb: libc6}]
assert ((generate-control example "1" amd64 $result.depends description) | str contains "Depends: libc6 (>= 2.35), libgcc-s1")

let incompatible = $manifest | update binaries.1.glibc_version_needed '2.36.1'
expect-error { resolve-manifest $incompatible $contents $packages bookworm } "bin/def needs glibc 2.36.1"
let unresolved = $manifest | update binaries.1.needed [libmissing.so.5]
expect-error { resolve-manifest $unresolved $contents $packages bookworm } "libmissing.so.5"
let refs = $manifest | update nix_store_refs [{file: bin/wrapper, refs: ['/nix/store/example']}]
expect-error { resolve-manifest $refs $contents $packages bookworm } "bin/wrapper"
assert equal (resolve-manifest $refs $contents $packages bookworm --ignore-nix-refs).resolution $result

with-workspace {|tmp|
    let arm_manifest = $manifest | update arch aarch64 | update binaries.0.needed [libc.so.6 ld-linux-aarch64.so.1]
    let arm = resolve-target $arm_manifest bookworm $env.TEST_MIRROR
    assert equal $arm.resolution.interpreter "/lib/ld-linux-aarch64.so.1"
    assert equal $arm.resolution.rpath ["/usr/lib/aarch64-linux-gnu" "/usr/lib"]
    assert equal $arm.resolution.depends $result.depends
}
