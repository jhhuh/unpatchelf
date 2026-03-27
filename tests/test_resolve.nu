use std assert
use ../src/resolve.nu *
use ../src/contents.nu [parse-contents, parse-packages]

def load-fixtures [] {
    let contents = (open tests/fixtures/contents_sample.txt | parse-contents)
    let packages = (open tests/fixtures/packages_sample.txt | parse-packages)
    {contents: $contents, packages: $packages}
}

def make-manifest [overrides: record = {}] {
    {
        arch: "x86_64",
        binaries: [
            {
                path: "/usr/bin/myapp",
                needed_libs: ["libc.so.6", "libgcc_s.so.1"],
                glibc_version_needed: "2.35",
                nix_store_refs: [],
            }
        ],
    } | merge $overrides
}

# Test: basic resolve
def test_basic_resolve [] {
    let fix = (load-fixtures)
    let manifest = (make-manifest)
    let result = (resolve-manifest $manifest $fix.contents $fix.packages "bookworm")

    assert equal $result.resolution.target "bookworm"
    assert equal $result.resolution.target_glibc_version "2.36"
    assert equal $result.resolution.interpreter "/lib64/ld-linux-x86-64.so.2"
    assert equal $result.resolution.rpath ["/usr/lib/x86_64-linux-gnu", "/usr/lib"]
    assert ("libc6 (>= 2.35)" in $result.resolution.depends)
    assert ("libgcc-s1" in $result.resolution.depends)
    print "PASS: test_basic_resolve"
}

# Test: glibc version too high
def test_glibc_version_fail [] {
    let fix = (load-fixtures)
    let manifest = (make-manifest {binaries: [
        {path: "/usr/bin/myapp", needed_libs: ["libc.so.6"], glibc_version_needed: "2.99", nix_store_refs: []}
    ]})
    let failed = (try { resolve-manifest $manifest $fix.contents $fix.packages "bookworm"; false } catch { true })
    assert $failed "expected glibc version check to fail"
    print "PASS: test_glibc_version_fail"
}

# Test: nix store refs should fail
def test_nix_store_refs_fail [] {
    let fix = (load-fixtures)
    let manifest = (make-manifest {binaries: [
        {path: "/usr/bin/myapp", needed_libs: ["libc.so.6"], glibc_version_needed: "2.35", nix_store_refs: ["/nix/store/abc-glibc"]}
    ]})
    let failed = (try { resolve-manifest $manifest $fix.contents $fix.packages "bookworm"; false } catch { true })
    assert $failed "expected nix store refs check to fail"
    print "PASS: test_nix_store_refs_fail"
}

# Test: nix store refs pass with --ignore-nix-refs
def test_nix_store_refs_ignored [] {
    let fix = (load-fixtures)
    let manifest = (make-manifest {binaries: [
        {path: "/usr/bin/myapp", needed_libs: ["libc.so.6"], glibc_version_needed: "2.35", nix_store_refs: ["/nix/store/abc-glibc"]}
    ]})
    let result = (resolve-manifest $manifest $fix.contents $fix.packages "bookworm" --ignore-nix-refs)
    assert equal $result.resolution.target "bookworm"
    print "PASS: test_nix_store_refs_ignored"
}

# Test: version-gt helper
def test_version_gt [] {
    assert (version-gt "2.36" "2.35")
    assert (not (version-gt "2.35" "2.36"))
    assert (not (version-gt "2.36" "2.36"))
    assert (version-gt "2.36.1" "2.36")
    assert (version-gt "3.0" "2.99")
    print "PASS: test_version_gt"
}

# Run all tests
test_version_gt
test_basic_resolve
test_glibc_version_fail
test_nix_store_refs_fail
test_nix_store_refs_ignored
print "All resolve tests passed."
