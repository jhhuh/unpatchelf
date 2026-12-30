use std assert
use support.nu *
use ../src/contents.nu *

let contents = open tests/fixtures/contents_sample.txt | parse-contents
assert equal ($contents | length) 12
assert equal $contents.0 {path: usr/bin/ls, package: coreutils}
assert equal ($contents | last | get path) "usr/share/doc/a file with spaces"
assert equal ("FILE LOCATION\nusr/lib/liba.so libs/a" | parse-contents | length) 1
assert equal (lookup-soname $contents "libc.so.6" "x86_64-linux-gnu") "libc6"
assert equal (lookup-soname ($contents | reverse) "libgcc_s.so.1" "x86_64-linux-gnu") "libgcc-s1"
assert equal (lookup-soname $contents "libssl.so.3" "x86_64-linux-gnu") "libssl3"
assert equal (lookup-soname $contents "ld-linux-x86-64.so.2" "x86_64-linux-gnu") "libc6"
expect-error { lookup-soname $contents "libc.so.6" "aarch64-linux-gnu" } "Unresolved SONAME"

let packages = open tests/fixtures/packages_sample.txt | parse-packages
assert equal ($packages | length) 4
assert equal (get-package-version $packages libc6) "2.36-9+deb12u9"
assert equal (get-package-version $packages zzz) "1:2.0-1"

with-workspace {|tmp|
    let files = fetch-indexes bookworm amd64 --mirror $env.TEST_MIRROR
    assert equal (open --raw $files.contents_file | bytes at 0..1) 0x[1f 8b]
    let data = load-indexes $files [libc.so.6 libgcc_s.so.1]
    assert equal ($data.contents | length) 3
    assert equal (lookup-soname $data.contents "libgcc_s.so.1" "x86_64-linux-gnu") libgcc-s1
    let arm = fetch-indexes bookworm arm64 --mirror $env.TEST_MIRROR
    assert ($files.packages_file != $arm.packages_file)
    assert equal (lookup-soname (load-indexes $arm [libc.so.6]).contents "libc.so.6" "aarch64-linux-gnu") libc6

    let dir = $tmp | path join mirror
    ^cp -r -- ($env.TEST_MIRROR | str replace "file://" "") $dir
    ^chmod -R u+w $dir
    let mirror = $"file://($dir)"
    let other = fetch-indexes bookworm amd64 --mirror $mirror
    assert ($files.contents_file != $other.contents_file)
    let main = $dir | path join dists/bookworm/main
    "lib/libfake.so libs/fake\n" | ^gzip -n | save -f ($main | path join Contents-amd64.gz)
    "corrupt" | save -f ($main | path join binary-amd64/Packages.gz)
    expect-error { fetch-indexes bookworm amd64 --mirror $mirror --refresh } "Could not refresh"
    let cached = fetch-indexes bookworm amd64 --mirror $mirror
    assert equal (open --raw $cached.contents_file) (open --raw $files.contents_file)
    assert equal (open --raw $cached.packages_file) (open --raw $files.packages_file)
    ^cp $files.packages_file ($main | path join binary-amd64/Packages.gz)
    ^touch -d '8 days ago' $cached.contents_file
    fetch-indexes bookworm amd64 --mirror $mirror | ignore
    assert ((open --raw $cached.contents_file) != (open --raw $files.contents_file))
}
