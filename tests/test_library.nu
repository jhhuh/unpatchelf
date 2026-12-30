use std assert
use support.nu *
use ../src/arch.nu *
use ../src/analyze.nu *
use ../src/library.nu *
use ../src/manifest.nu *
use ../src/resolve.nu *

with-workspace {|tmp|
    cd $tmp
    let opts = [-t bookworm "--mirror" $env.TEST_MIRROR]
    let lib = $env.LIBRARY_V1
    let source = $lib | path join lib/libuphello.so.1.0
    let original = open --raw $source | hash sha256
    let analyzed = (cli [analyze $lib]).stdout | from json
    assert ($analyzed.nix_store_refs.file | any {|p| $p == 'lib/libuphello.la' })
    $analyzed | to json | save library.json
    let analysis = cli [resolve library.json ...$opts "--library"]
    let plan = $analysis.stdout | from json
    assert equal $plan.resolution.library 'lib/libuphello.so.1.0'
    assert equal $plan.resolution.rpath []
    expect-error { validate-manifest ($plan | update resolution.library 'lib/other.so.1') --resolved } "resolution.library"
    expect-error { validate-manifest ($plan | reject resolution.library) --resolved } "resolution paths"
    expect-error { select-library ($analyzed | update binaries.0.soname null) } "SONAME"
    expect-error { select-library ($analyzed | update binaries.0.soname '../libuphello.so.1') } "Unsupported SONAME"
    expect-error { select-library ($analyzed | update binaries.0.soname 'libuphello.so.2') } "versioned filename"
    let two = $analyzed | update binaries ($analyzed.binaries | append $analyzed.binaries)
    expect-error { select-library $two } "one shared library"

    $analysis.stdout | save resolved.json
    mkdir elsewhere
    cd elsewhere
    let build = cli [build ../resolved.json -o library.deb]
    assert equal $build.stdout ""
    cli [package $lib ...$opts "--library" -o direct.deb] | ignore
    ^cmp library.deb direct.deb
    cli [package $source ...$opts "--library" "--name" libuphello1 "--version" '1.0' -o single.deb] | ignore
    ^cmp library.deb single.deb
    assert equal (^dpkg-deb -f library.deb Package | str trim) libuphello1
    assert equal (^dpkg-deb -f library.deb Multi-Arch | str trim) same
    assert equal (^dpkg-deb -I library.deb shlibs | str trim) 'libuphello 1 libuphello1 (>= 1.0)'
    assert equal (^dpkg-deb -I library.deb triggers | str trim) 'activate-noawait ldconfig'
    ^dpkg-deb -x library.deb payload
    let subdir = "payload/usr/lib" | path join (multiarch-tuple $plan.arch)
    let filename = $subdir | path join libuphello.so.1.0
    assert equal (^readlink ($subdir | path join libuphello.so.1) | str trim) libuphello.so.1.0
    assert equal (^stat -c '%a' $filename | str trim) '644'
    let dynamic = ^readelf -Wd $filename
    assert ($dynamic | str contains "[libuphello.so.1]")
    assert ($dynamic !~ 'RUNPATH|RPATH')
    assert equal (open --raw $filename | bytes index-of ('/nix/store/' | into binary)) (-1)
    assert equal (open --raw $source | hash sha256) $original
    let entries = ^find payload -not -type d -printf '%f\n' | lines | sort
    assert equal $entries [libuphello.so.1 libuphello.so.1.0]

    # Some builds already use the SONAME as the real filename. The package
    # must contain a regular file in that case, never a link to itself.
    ^cp $source libuphello.so.1
    cli [package libuphello.so.1 ...$opts "--library" "--name" libuphello1 "--version" '1.0' -o exact.deb] | ignore
    ^dpkg-deb -x exact.deb exact
    let exact = 'exact/usr/lib' | path join (multiarch-tuple $plan.arch) libuphello.so.1
    assert equal ($exact | path type) file
    assert equal (read-library-package exact.deb $plan.arch).soname libuphello.so.1

    cli [package $env.LIBRARY_V2 ...$opts "--library" "--previous" library.deb -o upgrade.deb] | ignore
    let symbols = ^dpkg-deb -I upgrade.deb symbols | lines
    assert (' uphello_message@Base 1.0' in $symbols)
    assert (' uphello_revision@Base 1.1' in $symbols)
    let removed = cli [package $lib ...$opts "--library" "--previous" upgrade.deb "--version" '1.2' -o upgrade-failed.deb] --fails
    assert ($removed.stderr | str contains "dpkg-gensymbols failed") $removed.stderr
    assert ($removed.stderr | str contains "uphello_revision@Base") $removed.stderr
    assert (not ('upgrade-failed.deb' | path exists))
    let downgrade = cli [package $lib ...$opts "--library" "--previous" upgrade.deb] --fails
    assert ($downgrade.stderr | str contains "must be newer")
    let overwrite = cli [package $env.LIBRARY_V2 ...$opts "--library" "--previous" library.deb -o library.deb] --fails
    assert ($overwrite.stderr | str contains "overwrite")
    ^cmp library.deb direct.deb

    let consumer = analyze-input $env.LIBRARY_CLIENT
    expect-error { resolve-target $consumer bookworm $env.TEST_MIRROR } "Unresolved SONAME libuphello.so.1"
    let unused = cli [package $env.HELLO ...$opts "--provider" library.deb] --fails
    assert ($unused.stderr | str contains "does not require")
    let other = if $consumer.arch == 'aarch64' { 'x86_64' } else { 'aarch64' }
    expect-error { resolve-target ($consumer | update arch $other) bookworm $env.TEST_MIRROR --provider library.deb } "does not match"
    $consumer | to json | save client.json
    for args in [[resolve client.json] [package $env.LIBRARY_CLIENT]] {
        let overwrite = cli [...$args ...$opts "--provider" library.deb -o library.deb] --fails
        assert ($overwrite.stderr | str contains "overwrite")
        ^cmp library.deb direct.deb
    }
    let implicit = $"uphello_1.0_(deb-arch $consumer.arch).deb"
    ^cp library.deb $implicit
    let collision = cli [package $env.LIBRARY_CLIENT ...$opts "--provider" $implicit] --fails
    assert ($collision.stderr | str contains "overwrite")
    ^cmp library.deb $implicit
    let self_dep = cli [package $env.LIBRARY_CLIENT ...$opts "--name" libuphello1 "--provider" library.deb] --fails
    assert ($self_dep.stderr | str contains "depend on itself")
    let client = cli [resolve client.json ...$opts "--provider" library.deb]
    let deps = ($client.stdout | from json).resolution
    assert ('libuphello1 (>= 1.0)' in $deps.depends)
    assert ({nix: $lib, deb: libuphello1} in $deps.closure_mapping)
    $client.stdout | save client-resolved.json
    cli [package $env.LIBRARY_CLIENT ...$opts "--provider" library.deb -o client.deb] | ignore
    let bad_provider = cli [resolve client.json ...$opts "--provider" client.deb] --fails
    assert ($bad_provider.stderr | str contains "shlibs")
    rm library.deb
    cli [build client-resolved.json -o detached.deb] | ignore
    ^cmp client.deb detached.deb
    assert ((^dpkg-deb -f client.deb Depends) | str contains 'libuphello1 (>= 1.0)')
    assert equal (glob $"($tmp)/unpatchelf*") []
}
