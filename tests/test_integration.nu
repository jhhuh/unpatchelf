use std assert
use support.nu *
use ../src/arch.nu *

with-workspace {|tmp|
    let mirror = ["--target" bookworm "--mirror" $env.TEST_MIRROR]
    let help = cli ["--help"]
    for command in [analyze resolve build package] { assert ($help.stdout | str contains $command) }
    assert ((cli [package $env.HELLO] --fails).stderr | str contains "--target")
    let single = $env.HELLO | path join bin hello
    assert ((cli [package $single ...$mirror] --fails).stderr | str contains "--name and --version")
    let elsewhere = $tmp | path join elsewhere
    mkdir $elsewhere
    for input in [$single $env.HELLO] {
        cd $tmp
        let metadata = if $input == $single { ["--name" hello "--version" "1.0"] } else { [] }
        let analysis = cli [analyze $input]
        let m = $analysis.stdout | from json
        assert equal $m.schema_version 1
        assert equal $m.binaries.0.source $single
        assert equal ("package" in $m) ($input == $env.HELLO)
        $analysis.stdout | save -f analysis.json
        let resolve = cli [resolve analysis.json ...$mirror "--refresh"]
        assert ($resolve.stderr | str contains "Downloading")
        let r = $resolve.stdout | from json
        assert equal $r.resolution.depends ["libc6 (>= 2.34)"]
        $resolve.stdout | save -f resolved.json
        let overwrite = cli [build resolved.json ...$metadata -o resolved.json] --fails
        assert ($overwrite.stderr | str contains "overwrite")
        assert equal (open resolved.json) $r
        cd $elsewhere
        if $input == $single {
            assert ((cli [build ../resolved.json] --fails).stderr | str contains "--name and --version")
        }
        let build = cli [build ../resolved.json ...$metadata -o staged.deb]
        assert equal $build.stdout ""
        assert equal ($build.stderr | str contains 'retains Nix references') ($input == $single)
        cli [package $input ...$mirror ...$metadata -o direct.deb] | ignore
        cli [build ../resolved.json ...$metadata -o repeated.deb] | ignore
        ^cmp staged.deb direct.deb
        ^cmp staged.deb repeated.deb
        assert equal (^ar t staged.deb | lines) [debian-binary control.tar.gz data.tar.gz]
        let control = ^ar p staged.deb control.tar.gz | ^tar -xzO ./control
        assert ($control | str contains "Package: hello")
        assert ($control | str contains "Depends: libc6 (>= 2.34)")
        assert equal (^dpkg-deb -f staged.deb Architecture | str trim) (deb-arch $m.arch)
        let listing = ^ar p staged.deb data.tar.gz | ^tar --numeric-owner -tzv
        assert ($listing =~ '(?m)^-rwxr-xr-x 0/0\s+.*\./usr/bin/hello$')
        assert equal ($listing | str contains './usr/share/info/hello.info') ($input == $env.HELLO)
        ^dpkg-deb -x staged.deb extracted
        let file = "extracted/usr/bin/hello"
        assert equal (^patchelf --print-interpreter $file | str trim) (interpreter-path $m.arch)
        assert equal (^patchelf --print-rpath $file | str trim) ($r.resolution.rpath | str join ':')
        let catalog = 'extracted/usr/share/locale/fr/LC_MESSAGES/hello.mo'
        let source_path = $"($env.HELLO)/share/locale"
        let data = open --raw $file
        assert equal ($catalog | path exists) ($input == $env.HELLO)
        assert equal (($data | bytes index-of ($source_path | into binary)) >= 0) ($input == $single)
        if $input == $env.HELLO {
            assert (($data | bytes index-of ("/usr/share/locale" | into binary | bytes add --end 0x[00])) >= 0)
            assert equal ($data | bytes index-of ("/nix/store/" | into binary)) (-1)
        }
    }
    assert ((open --raw $single | bytes index-of ($"($env.HELLO)/share/locale" | into binary)) >= 0)

    cd $tmp
    ^cp $single writable
    ^chmod u+w writable
    ^ln writable second-name
    cli [analyze writable -o safe.json] | ignore
    for args in [[analyze writable] [resolve safe.json ...$mirror]] {
        for output in [writable second-name] {
            let result = cli [...$args -o $output] --fails
            assert ($result.stderr | str contains "overwrite")
            ^cmp $single writable
        }
    }
    mkdir wrapped-1/bin
    ^cp $single wrapped-1/bin/hello
    "#!/nix/store/abc12345678901234567890123456789-bash-5.2/bin/bash\n" | save wrapped-1/bin/wrapper
    cli [analyze wrapped-1 -o wrapper.json] | ignore
    for action in [[resolve wrapper.json] [package wrapped-1]] {
        let fail = cli [...$action ...$mirror] --fails
        assert ($fail.stderr | str contains "bin/wrapper")
        assert equal $fail.stdout ""
        let ok = cli [...$action ...$mirror "--ignore-nix-refs"]
        assert ($ok.stderr | str contains "Warning:")
        assert ($ok.stderr | str contains "bin/wrapper")
        if $action.0 == resolve { assert equal ($ok.stdout | from json).resolution.target bookworm }
    }
    assert ((cli [analyze missing] --fails).stderr | str contains "Missing")
    '{}' | save old.json
    assert ((cli [resolve old.json ...$mirror] --fails).stderr | str contains "schema_version")
}
