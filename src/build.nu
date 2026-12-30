use arch.nu *
use manifest.nu validate-manifest
use elf.nu is-elf
use locale.nu *
use nix-closure.nu file-store-refs
use library.nu *

export def generate-control [
    name: string, version: string, architecture: string,
    depends: list<string>, description: string
]: nothing -> string {
    if $name !~ '^[a-z0-9][a-z0-9+.-]+$' { error make $"Invalid Debian package name '($name)'. Set --name." }
    if $version !~ '^[0-9][a-zA-Z0-9.+:~-]*$' { error make $"Invalid Debian package version '($version)'. Set --version." }
    if ($description | str trim | is-empty) or ([$description ...$depends] | any {|s| $s =~ '[\r\n]' }) {
        error make "Expected a nonempty description and single-line Debian control fields"
    }
    let dependencies = if ($depends | is-not-empty) { [$"Depends: ($depends | str join ', ')"] } else { [] }
    [
        $"Package: ($name)"
        $"Version: ($version)"
        $"Architecture: ($architecture)"
        "Maintainer: unpatchelf <unpatchelf@generated>"
        $"Description: ($description)"
        ...$dependencies
        ""
    ] | str join "\n"
}

export def check-metadata [manifest: record, name: any, version: any] {
    if $manifest.package? == null and (($name | is-empty) or ($version | is-empty)) {
        error make "Single-file packaging requires both --name and --version"
    }
}

export def protect-input [output: any, input: any, label: string] {
    if $output == null or $input == null { return }
    let dest = $output | path expand
    # The filesystem can give the same inode multiple names. A direct
    # JSON save through a hardlink would also truncate the source.
    if $dest == ($input | path expand) or (($dest | path exists) and (^test $dest -ef $input | complete).exit_code == 0) {
        error make $"Output would overwrite the ($label)"
    }
}

def mapped-path [layout: record, root: string, relative: string] {
    let parts = $relative | path split
    if $parts.0 not-in $layout { error make $"Unsupported payload location ($relative) in output" }
    $root | path join ($layout | get $parts.0) ...($parts | skip 1)
}

# A link across trees (e.g. bin/tool -> ../lib/tool) may need a new relative
# target because lib/ moves one level deeper. Keep other relative links intact.
def relocate-links [layout: record, base: string, root: string] {
    let links = ^find $base -type l -printf '%P\0' | split row (char nul) | where {|path| $path != "" }
    for path in $links {
        if ($path | path split | first) not-in $layout { continue }
        let original = $base | path join $path
        let target = ^readlink -- $original | str trim --right
        let resolved = ^realpath -e -- $original | complete
        if ($target | str starts-with "/") or $resolved.exit_code != 0 or not ($resolved.stdout | str starts-with $"($base)/") {
            error make $"Unsupported absolute, dangling or escaping symlink ($path) -> ($target)"
        }
        let link = mapped-path $layout $root $path
        let expected = mapped-path $layout $root ($resolved.stdout | str trim --right | path relative-to $base)
        if ($link | path expand) != $expected {
            ^ln --symbolic --force --no-target-directory --relative -- $expected $link
        }
    }
}

def warn-remaining [file: string, path: string] {
    let remaining = file-store-refs $file
    if ($remaining | is-not-empty) {
        print --stderr $"Warning: ELF ($path) retains Nix references after relocation: ($remaining | str join ', '). Check runtime data paths."
    }
}

def stage-payload [manifest: record, root: string] {
    let tuple = multiarch-tuple $manifest.arch
    let layout = {
        bin: usr/bin, sbin: usr/sbin, lib: $"usr/lib/($tuple)",
        libexec: usr/libexec, share: usr/share, include: usr/include, etc: etc
    }
    if $manifest.package? != null {
        let base = $manifest.package.store_path
        if ($base | path type) != dir { error make $"Missing source directory ($base)" }
        for entry in ($layout | transpose from to) {
            let src = $base | path join $entry.from
            if ($src | path type) == null { continue }
            if ($src | path type) != dir { error make $"Expected a directory at ($src)" }
            let dest = $root | path join $entry.to
            mkdir ($dest | path dirname)
            ^cp -a --no-preserve=ownership -- $src $dest
        }
    } else {
        let binary = $manifest.binaries.0
        mkdir ($root | path join usr/bin)
        ^cp -p -- $binary.source ($root | path join usr/bin $binary.path)
    }

    ^chmod -R u+rwX,go+rX,go-w,a-s -- $root
    if $manifest.package? != null {
        relocate-links $layout $manifest.package.store_path $root
        link-bundled-libraries $manifest.binaries ($root | path join $layout.lib)
    }
    let catalogs = $manifest.package? != null and (has-catalogs $root)
    for b in $manifest.binaries {
        let dest = if $manifest.package? == null {
            $root | path join usr/bin $b.path
        } else {
            mapped-path $layout $root $b.path
        }
        if ($dest | path type) != file or not (is-elf $dest) {
            error make $"Missing staged ELF for ($b.source)"
        }
        let args = if $b.interpreter != null { ["--set-interpreter" $manifest.resolution.interpreter] } else { [] }
        if $b.interpreter != null or ($b.needed | is-not-empty) or ($b.rpath | is-not-empty) {
            ^patchelf ...$args --set-rpath ($manifest.resolution.rpath | str join ':') $dest
        }
        if $catalogs { relocate-catalogs $dest $manifest.package.store_path }
        warn-remaining $dest $b.path
    }
}

export def build-deb [
    resolved: record,
    --name: string, --version: string, --output: string,
    --description: string = "Package converted from Nix by unpatchelf",
    --previous: string, --preserve: list<string> = []
] {
    validate-manifest $resolved --resolved
    check-metadata $resolved $name $version
    let lib = if 'library' in $resolved.resolution { select-library $resolved }
    if $previous != null and $lib == null { error make "--previous requires a --library resolution" }
    let pkg = $name | default $lib.name? | default $resolved.package?.name?
    let ver = $version | default $resolved.package?.version?
    let arch = deb-arch $resolved.arch
    if ($resolved.resolution.depends | any {|dep| ($dep | split row ' ' | first) == $pkg }) {
        error make $"Package ($pkg) would depend on itself. Choose a distinct --name or check its library provider."
    }
    let fields = generate-control $pkg $ver $arch $resolved.resolution.depends $description
    let control = if $lib == null { $fields } else {
        $fields + "Section: libs\nMulti-Arch: same\n"
    }
    let sources = if $lib == null { $resolved.binaries } else { [$lib.binary] }
    for b in $sources {
        if ($b.source | path type) != file { error make $"Missing source file ($b.source). Restore the original input." }
    }
    let out = $output | default $"($pkg)_($ver)_($arch).deb"
    let destination = $out | path expand --no-symlink
    for source in $resolved.binaries.source { protect-input $out $source "source file" }
    protect-input $out $previous "previous library package"
    for input in $preserve { protect-input $out $input "input file" }
    let epoch = $env.SOURCE_DATE_EPOCH? | default "1" | into string
    if $epoch !~ '^[0-9]+$' { error make "Expected a nonnegative integer SOURCE_DATE_EPOCH" }

    let tmp = mktemp -d -p ($env.TMPDIR? | default $nu.temp-dir) 'unpatchelf.XXXXXXXX'
    try {
        let root = $tmp | path join root
        let archive = $tmp | path join package.deb
        mkdir $root
        mkdir ($root | path join DEBIAN)
        if $lib == null {
            stage-payload $resolved $root
        } else {
            let file = stage-library $lib $resolved.arch $root
            warn-remaining $file $lib.binary.path
            library-control $root $lib $resolved.arch $pkg $ver $previous
        }
        $control | save ($root | path join DEBIAN control)
        ^chmod 0755 ($root | path join DEBIAN)
        ^chmod 0644 ($root | path join DEBIAN control)
        ^find $root -exec touch -h -d $"@($epoch)" '{}' +
        with-env {SOURCE_DATE_EPOCH: $epoch} {
            ^dpkg-deb --root-owner-group -Zgzip --build $root $archive out> /dev/null
        }
        ^mv -fT -- $archive $destination
    } catch {|err|
        ^chmod -R u+rwX -- $tmp
        rm -rf $tmp
        error make {msg: $"Failed to build ($out)", inner: [$err]}
    }
    rm -rf $tmp
    $out
}
