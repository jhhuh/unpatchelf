use std assert
use support.nu *
use ../src/analyze.nu *
use ../src/arch.nu *
use ../src/resolve.nu *
use ../src/build.nu *

let ctrl = generate-control "mypackage" "1.2.3" "amd64" ["libc6 (>= 2.35)" "libssl3"] "A test package"
assert ($ctrl | str contains "Package: mypackage")
assert ($ctrl | str contains "Version: 1.2.3")
assert ($ctrl | str contains "Architecture: amd64")
assert ($ctrl | str contains "Depends: libc6 (>= 2.35), libssl3")
assert ($ctrl | str contains "Description: A test package")
expect-error { generate-control "app" "1" amd64 [] "bad\nVersion: 1" } "single-line"
expect-error { generate-control "../app" "1" amd64 [] app } "Invalid Debian package name"

with-workspace {|tmp|
    let src = $tmp | path join "example's output-1"
    for dir in [bin sbin lib share/docs etc include libexec] { mkdir ($src | path join $dir) }
    let static = $src | path join bin static
    "void _start(void) { for (;;) {} }" | ^cc -x c - -static -nostdlib -o $static
    let so = $src | path join lib libtest.so.1
    "int test(void) { return 1; }" | ^cc -x c - -shared -fPIC -nostdlib -o $so
    ^patchelf --set-rpath /nix/store/original/lib $so
    ^ln -s libtest.so.1 ($src | path join lib libtest.so)
    ^ln -s static ($src | path join bin shortcut)
    ^ln -s ../lib/libtest.so.1 ($src | path join bin libalias)
    for path in [sbin/hello libexec/helper] { ^cp ($env.HELLO | path join bin hello) ($src | path join $path) }
    for path in [share/docs/.hidden etc/example.conf include/test.h] { "test" | save ($src | path join $path) }
    let manifest = analyze-input $src --name example
    let resolved = resolve-target $manifest bookworm $env.TEST_MIRROR
    let tuple = multiarch-tuple $resolved.arch
    let out = $tmp | path join "spaces and 'quotes'.deb"
    assert equal (build-deb $resolved --output $out) $out
    let root = $tmp | path join extracted
    ^dpkg-deb -x $out $root
    for path in [usr/share/docs/.hidden etc/example.conf usr/include/test.h] {
        assert equal (open --raw ($root | path join $path)) test
    }
    assert equal (^readlink ($root | path join usr/bin/shortcut) | str trim) static
    assert equal (^readlink ($root | path join usr/lib $tuple libtest.so) | str trim) libtest.so.1
    let library = $root | path join usr/lib $tuple libtest.so.1
    assert equal (^readlink ($root | path join usr/bin/libalias) | str trim) $"../lib/($tuple)/libtest.so.1"
    assert equal (^patchelf --print-rpath $library | str trim) ($resolved.resolution.rpath | str join ':')
    assert (not (^readelf -l $library | str contains INTERP))
    assert equal (open --raw $static) (open --raw ($root | path join usr/bin/static))
    for path in [usr/sbin/hello usr/libexec/helper] {
        assert equal (^patchelf --print-interpreter ($root | path join $path) | str trim) $resolved.resolution.interpreter
    }
    let static_only = resolve-target (analyze-input $static) bookworm $env.TEST_MIRROR
    assert equal $static_only.resolution.depends []
    let invalid = $src | path join bin escape
    ^ln -s /outside $invalid
    expect-error { build-deb $resolved --output $out } "symlink"
    rm $invalid
    expect-error { build-deb $resolved --output ($tmp | path join missing/out.deb) } "Failed to build"
    assert equal (glob $"($tmp)/unpatchelf.*") []
    rm $static
    expect-error { build-deb $resolved --output $out } "Missing source file"
    expect-error { build-deb $static_only --output $out } "--name and --version"
}

with-workspace {|tmp|
    # Simulate an output that carries a provider but has lost its SONAME link.
    let base = $tmp | path join bundled-1.0
    mkdir ($base | path join bin) ($base | path join lib)
    ^cp ($env.LIBRARY_CLIENT | path join bin/uphello) ($base | path join bin)
    ^cp ($env.LIBRARY_V1 | path join lib/libuphello.so.1.0) ($base | path join lib)
    let plan = resolve-target (analyze-input $base) bookworm $env.TEST_MIRROR
    assert (not ($plan.resolution.depends | any {|d| $d =~ 'libuphello' }))
    let archive = $tmp | path join bundled.deb
    let root = $tmp | path join unpacked
    let name = "libuphello.so.1"
    let link = $base | path join lib $name
    build-deb $plan --output $archive | ignore
    ^dpkg-deb -x $archive $root
    let installed = $root | path join usr/lib (multiarch-tuple $plan.arch) $name
    assert equal (^readlink $installed | str trim) libuphello.so.1.0
    assert (not ($link | path exists))
    ^ln -s libuphello.so.1.0 $link
    let original = $tmp | path join original.deb
    build-deb $plan --output $original | ignore
    ^cmp $archive $original
    ^ln -sfn ../bin/uphello $link
    expect-error { build-deb $plan --output $original } "Conflicting bundled SONAME"
    ^cmp $archive $original
    rm $link
    ^cp ($env.LIBRARY_V2 | path join lib/libuphello.so.1.1) ($base | path join lib)
    expect-error { resolve-target (analyze-input $base) bookworm $env.TEST_MIRROR } "Ambiguous bundled SONAME"
}
