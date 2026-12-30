use arch.nu *
use contents.nu *
use manifest.nu validate-manifest
use library.nu [bundled-libraries select-library read-library-package]
use versions.nu max-version
export use versions.nu version-gt

def check-refs [manifest: record, ignore: bool] {
    let refs = $manifest.nix_store_refs? | default []
    if ($refs | is-empty) { return }
    let message = $"Non-ELF files contain /nix/store/ references in ($refs.file | str join ', ')"
    if not $ignore { error make $"($message). Remove the references or pass --ignore-nix-refs." }
    print --stderr $"Warning: ($message). These files may fail outside Nix."
}

def select-payload [manifest: record, library: bool, provider: any, ignore: bool] {
    validate-manifest $manifest
    let binaries = if $library {
        # The library package contains only this ELF and a generated link.
        [(select-library $manifest).binary]
    } else {
        check-refs $manifest $ignore
        $manifest.binaries
    }
    let local = bundled-libraries $binaries | each { get soname }
    let needed = $binaries.needed | flatten | uniq | where {|s| $s not-in $local } | sort
    let supplied = if $provider != null {
        let lib = read-library-package $provider $manifest.arch
        if $lib.soname not-in $needed {
            error make $"Provider ($lib.name) supplies ($lib.soname), which the selected payload does not require"
        }
        $lib | reject symbols
    }
    {manifest: $manifest, library: $library, binaries: $binaries, needed: $needed, provider: $supplied}
}

def resolve-deps [payload: record, contents: list<record>, packages: list<record>, target: string] {
    let manifest = $payload.manifest
    let multiarch = multiarch-tuple $manifest.arch
    let version = get-package-version $packages libc6
    let parsed = $version | parse -r '^(?:[0-9]+:)?(?<glibc>\d+\.\d+(?:\.\d+)*)'
    if ($parsed | is-empty) { error make $"Cannot parse libc6 version ($version) from Packages.gz" }
    let glibc = $parsed.0.glibc
    let max = $payload.binaries | each { get glibc_version_needed } | max-version
    if $max != null and (version-gt $max $glibc) {
        let file = $payload.binaries | where glibc_version_needed == $max | first | get path
        error make $"($file) needs glibc ($max) but ($target) has ($glibc). Use a newer target or rebuild against an older glibc."
    }

    let providers = $payload.needed | each {|soname|
        if $payload.provider?.soname? == $soname {
            {soname: $soname, deb: $payload.provider.name, depends: $payload.provider.depends}
        } else {
            let deb = lookup-soname $contents $soname $multiarch
            {soname: $soname, deb: $deb, depends: $deb}
        }
    }
    let deps = $providers | each { get depends } | uniq | sort
    let libc = if $max != null {
        [(['libc6 (>= ' $max ')'] | str join)]
    } else if libc6 in $deps or ($payload.binaries | any {|b| $b.interpreter != null }) {
        [libc6]
    } else { [] }
    let mapping = $manifest.closure? | default [] | each {|dep|
        $providers | where {|p| $p.soname in $dep.provides }
            | each {|p| {nix: $dep.store_path, deb: $p.deb} }
    } | flatten | uniq
    let resolution = {
        target: $target
        target_glibc_version: $glibc
        interpreter: (interpreter-path $manifest.arch)
        rpath: (if $payload.library { [] } else { [$"/usr/lib/($multiarch)" "/usr/lib"] })
        depends: ($libc | append ($deps | where {|p| $p != "libc6" }))
        closure_mapping: $mapping
    }
    let plan = if $payload.library {
        $resolution | insert library $payload.binaries.0.path
    } else { $resolution }
    $manifest | upsert resolution $plan
}

# Accept parsed indexes for unit tests and callers with their own data.
export def resolve-manifest [
    manifest: record, contents: list<record>, packages: list<record>, target: string,
    --ignore-nix-refs, --library, --provider: string
] {
    let payload = select-payload $manifest $library $provider $ignore_nix_refs
    resolve-deps $payload $contents $packages $target
}

export def resolve-target [
    manifest: record, target: string, mirror: string, --refresh, --ignore-nix-refs,
    --library, --provider: string
] {
    let payload = select-payload $manifest $library $provider $ignore_nix_refs
    let files = fetch-indexes $target (deb-arch $manifest.arch) --mirror $mirror --refresh=$refresh
    let indexes = load-indexes $files $payload.needed
    resolve-deps $payload $indexes.contents $indexes.packages $target
}
