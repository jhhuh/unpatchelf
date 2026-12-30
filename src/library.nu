# Runtime shared libraries for Debian. Public headers, linker-only symlinks
# and static archives belong to a separate development package.
use arch.nu *
use elf.nu analyze-elf

# A bundled provider can stand in for a Debian dependency only if the
# loader will find it by this name in the relocated multiarch directory.
export def bundled-libraries [binaries: list<record>] {
    let needed = $binaries.needed | flatten | uniq
    let providers = $binaries | where {|b|
        $b.elf_type == DYN and $b.interpreter == null and $b.path =~ '^lib/[^/]+$'
    } | each {|b|
        let file = $b.path | path basename
        {file: $file, soname: ($b.soname | default $file)}
    } | where {|lib| $lib.soname in $needed }
    for lib in $providers {
        if $lib.soname in ["" "." ".."] or ($lib.soname | str contains '/') {
            error make $"Unsafe bundled SONAME ($lib.soname)"
        }
    }
    let duplicates = $providers | each { get soname } | uniq --repeated
    if ($duplicates | is-not-empty) { error make $"Ambiguous bundled SONAME ($duplicates | str join ', ')" }
    $providers
}

export def link-bundled-libraries [binaries: list<record>, dir: string] {
    for lib in (bundled-libraries $binaries) {
        if $lib.soname == $lib.file { continue }
        let link = $dir | path join $lib.soname
        if ($link | path type) == null {
            ^ln -sT -- $lib.file $link
        } else if ($link | path expand --strict) != ($dir | path join $lib.file) {
            error make $"Conflicting bundled SONAME ($lib.soname). Expected a link to ($lib.file)."
        }
    }
}

def split-soname [name: string] {
    let parts = $name | parse -r '^(?<stem>lib[A-Za-z0-9.+_-]+)\.so\.(?<abi>[0-9]+)$'
    if ($parts | is-empty) or $name == "libc.so.6" {
        error make $"Unsupported SONAME '($name)'. Expected libNAME.so.MAJOR for an application library."
    }
    $parts | first
}

export def select-library [manifest: record] {
    let candidates = $manifest.binaries | where {|b|
        ($b.elf_type == DYN and $b.interpreter == null and $b.soname != null
            and ($manifest.package? == null or $b.path =~ '^lib/[^/]+$'))
    }
    if ($candidates | length) != 1 {
        error make "Expected one shared library with a SONAME directly in lib/. Analyze a single versioned .so file to disambiguate."
    }
    let b = $candidates.0
    let parts = split-soname $b.soname
    let filename = $b.source | path basename
    let suffix = $filename | str substring ($b.soname | str length)..
    if not ($filename | str starts-with $b.soname) or $suffix !~ '^(\.[0-9]+)*$' {
        error make $"Expected ($b.soname) or a more specific versioned filename, got ($filename)"
    }
    let stem = $parts.stem | str downcase | str replace --all '_' '-'
    let sep = if $stem =~ '[0-9]$' { '-' } else { '' }
    $parts | merge {binary: $b, filename: $filename, name: $"($stem)($sep)($parts.abi)"}
}

def verify-object [path: string, soname: string, arch: string] {
    let info = analyze-elf $path
    if $info.elf_type != DYN or $info.interpreter != null or $info.soname != $soname or (readelf-machine-to-arch $info.machine) != $arch {
        error make $"Expected a ($arch) shared library with SONAME ($soname) at ($path)"
    }
    $info
}

# Read only trusted packages, as with the other inputs to the converter.
# dpkg-deb extracts into a fresh private directory without running scripts.
def inspect-package [root: string, arch: string] {
    let control = $root | path join DEBIAN
    let fields = open --raw ($control | path join control)
    let actual = $fields | parse -r '(?m)^Architecture: (?<arch>\S+)$' | get -o 0.arch
    if $actual != (deb-arch $arch) { error make $"Library package architecture ($actual) does not match ($arch)" }
    let name = $fields | parse -r '(?m)^Package: (?<name>[a-z0-9][a-z0-9+.-]+)$' | get -o 0.name
    let version = $fields | parse -r '(?m)^Version: (?<version>[0-9][a-zA-Z0-9.+:~-]*)$' | get -o 0.version
    let shlibs = $control | path join shlibs
    if $name == null or $version == null or ($shlibs | path type) != file {
        error make "Expected a runtime library package built with --library and versioned shlibs metadata"
    }
    let entry = open --raw $shlibs | str trim | parse -r '^(?<stem>\S+) (?<abi>\d+) (?<dep>.+)$'
    let depends = [$name ' (>= ' $version ')'] | str join
    if ($entry | length) != 1 or $entry.0.dep != $depends { error make "Invalid library package shlibs entry" }
    let soname = $"($entry.0.stem).so.($entry.0.abi)"
    split-soname $soname | ignore
    let symbols = open --raw ($control | path join symbols)
    if not ($symbols | str starts-with $"($soname) ($name) #MINVER#\n") {
        error make $"Library package symbols do not match ($soname) and ($name)"
    }
    let dir = $root | path join usr/lib (multiarch-tuple $arch)
    let link = $dir | path join $soname
    let real = $link | path expand --strict
    if ($real | path dirname) != $dir or ($real | path type) != file {
        error make $"Invalid SONAME link for ($soname)"
    }
    verify-object $real $soname $arch | ignore
    {name: $name, version: $version, soname: $soname, depends: $depends, symbols: $symbols}
}

export def read-library-package [file: string, arch: string] {
    let archive = $file | path expand --strict
    let tmp = mktemp -d -p ($env.TMPDIR? | default $nu.temp-dir) 'unpatchelf-provider.XXXXXXXX'
    let info = try {
        ^dpkg-deb --raw-extract $archive $tmp
        inspect-package $tmp $arch
    } catch {|err|
        rm -rf $tmp
        error make {msg: $"Invalid library package ($file)", inner: [$err]}
    }
    rm -rf $tmp
    $info
}

export def stage-library [library: record, arch: string, root: string] {
    let b = $library.binary
    let dir = $root | path join usr/lib (multiarch-tuple $arch)
    let file = $dir | path join $library.filename
    mkdir $dir
    ^install -m0644 -- $b.source $file
    let actual = verify-object $file $b.soname $arch
    if $actual.needed != $b.needed or $actual.glibc_version_needed != $b.glibc_version_needed {
        error make $"Library requirements changed for ($b.source). Analyze and resolve again."
    }
    if ($actual.rpath | is-not-empty) {
        # Removing the tag alone leaves its old string in .dynstr. Clear
        # the value first so Nix does not retain an unused store dependency.
        ^patchelf --set-rpath "" $file
        ^patchelf --remove-rpath $file
    }
    let staged = verify-object $file $b.soname $arch
    if ($staged.rpath | is-not-empty) or $staged.needed != $actual.needed {
        error make $"Unexpected runtime linkage after staging ($b.soname)"
    }
    if $library.filename != $b.soname { ^ln -s -- $library.filename ($dir | path join $b.soname) }
    $file
}

export def library-control [
    root: string, library: record, arch: string, name: string, version: string, previous: any
] {
    let tmp = $root | path dirname
    let control = $root | path join DEBIAN
    let soname = $library.binary.soname
    let file = $root | path join usr/lib (multiarch-tuple $arch) $library.filename
    let shlibs = [$library.stem " " $library.abi " " $name " (>= " $version ")\n"] | str join
    $shlibs | save ($control | path join shlibs)
    "activate-noawait ldconfig\n" | save ($control | path join triggers)

    # dpkg-gensymbols requires a source control stanza even with -p, -v
    # and -P. Never consult a caller's debian/ directory for the baseline.
    let debian = $tmp | path join debian
    mkdir $debian
    $"Source: ($name)\n\nPackage: ($name)\nArchitecture: any\nDescription: Runtime library\n" | save ($debian | path join control)
    if $previous != null {
        let prior = read-library-package $previous $arch
        if $prior.name != $name or $prior.soname != $soname {
            error make $"Previous package must provide ($soname) as ($name)"
        }
        let order = ^dpkg --compare-versions $prior.version lt $version | complete
        if $order.exit_code != 0 { error make $"Version ($version) must be newer than previous version ($prior.version)" }
        $prior.symbols | save ($debian | path join symbols)
    }
    let output = $control | path join symbols
    let result = do {
        cd $tmp
        ^dpkg-gensymbols -c1 $"-p($name)" $"-P($root)" $"-v($version)" $"-a(deb-arch $arch)" $"-e($file)" $"-O($output)" | complete
    }
    if $result.exit_code != 0 {
        let missing = $result.stdout | parse -r '(?m)^\+#MISSING: [^#]+# (?<symbol>\S+)' | get symbol
        let reason = if ($missing | is-not-empty) {
            $"removed exports ($missing | str join ', '). Check the library ABI and SONAME."
        } else { $result.stderr | str trim }
        error make $"dpkg-gensymbols failed for ($soname) — ($reason)"
    }
    if ($output | path type) != file or (open --raw $output | lines | length) < 2 {
        error make $"No public symbols found in ($soname)"
    }
    ^chmod 0644 ($control | path join shlibs) ($control | path join triggers) $output
}
