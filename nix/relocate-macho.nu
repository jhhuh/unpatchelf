# Run only inside the mkHomebrewCask derivation, with trusted Nix inputs.
# Accept a deliberately small set of Mach-O load commands. In particular,
# a weak load, re-export or LC_RPATH must never disappear from the inventory.
const COMMANDS = [
    LC_SEGMENT_64 LC_SYMTAB LC_DYSYMTAB LC_UUID LC_BUILD_VERSION LC_SOURCE_VERSION
    LC_MAIN LC_UNIXTHREAD LC_FUNCTION_STARTS LC_DATA_IN_CODE LC_CODE_SIGNATURE
    LC_DYLD_CHAINED_FIXUPS LC_DYLD_EXPORTS_TRIE LC_DYLD_INFO_ONLY
    LC_ID_DYLIB LC_LOAD_DYLIB LC_LOAD_DYLINKER
]

def run [tool: string, ...args: string] {
    let result = ^$tool ...$args | complete
    if $result.exit_code != 0 {
        error make $"($tool) failed for ($args | str join ' ') — ($result.stderr | str trim)"
    }
    $result.stdout
}

def inspect [file: string, cpu: string, kind: string, floor: int] {
    if (open --raw $file | bytes at 0..3) != 0x[cf fa ed fe] {
        error make $"Expected a thin 64-bit Mach-O file at ($file)"
    }
    let text = run llvm-otool '-v' '-l' $file
    let headers = $text | parse -r '(?m)^MH_MAGIC_64\s+(?<cpu>\S+)\s+ALL\s+(?:0x00|LIB64)\s+(?<kind>\S+)\s+(?<count>\d+)'
    if ($headers | length) != 1 or $headers.0.cpu != ($cpu | str upcase) or $headers.0.kind != $kind {
        error make $"Expected a thin ($cpu) Mach-O ($kind) at ($file)"
    }
    let commands = $text | parse -r '(?m)^\s*cmd\s+(?<cmd>\S+)' | get cmd
    if ($commands | length) != ($headers.0.count | into int) {
        error make $"Incomplete load commands in ($file)"
    }
    let targets = $text | parse -r '(?s)cmd LC_BUILD_VERSION\s+cmdsize \d+\s+platform (?<platform>\S+)\s+sdk \S+\s+minos (?<minos>[\d.]+)'
    if ($targets | length) != 1 or $targets.0.platform != 'macos' {
        error make $"Expected one macOS build target in ($file)"
    }
    for cmd in $commands {
        if $cmd not-in $COMMANDS { error make $"Unsupported ($cmd) in ($file)" }
    }
    let minos = $targets.0.minos
    let version = $minos | split row '.' | each { into int }
    if $version.0 > $floor or ($version.0 == $floor and ($version | skip 1 | any {|part| $part > 0 })) {
        error make $"($file) requires macOS ($minos), newer than the cask floor ($floor).0"
    }

    let named = $text | parse -r '(?m)^\s*cmd (?<cmd>LC_(?:ID_DYLIB|LOAD_DYLIB|LOAD_DYLINKER))\s+cmdsize \d+\s+name (?<name>\S+) \(offset \d+\)'
    let loaders = $named | where cmd == LC_LOAD_DYLINKER | get name
    let ids = $named | where cmd == LC_ID_DYLIB | get name
    let imports = $named | where cmd == LC_LOAD_DYLIB | get name
    if (($commands | where {|c| $c in [LC_ID_DYLIB LC_LOAD_DYLIB LC_LOAD_DYLINKER] } | length) != ($named | length)
        or ($kind == 'EXECUTE' and ($loaders != ['/usr/lib/dyld'] or ($ids | is-not-empty)))
        or ($kind == 'DYLIB' and (($loaders | is-not-empty) or ($ids | length) != 1))) {
        error make $"Invalid loader, library ID or imports in ($file)"
    }
    let signed = 'LC_CODE_SIGNATURE' in $commands
    if $signed {
        let directory = run rcodesign extract code-directory $file
        if $directory !~ '(?m)^\s*ADHOC( \| LINKER_SIGNED)?,' or (run rcodesign extract superblob $file) =~ 'slot: .*Entitlement' {
            error make $"Refusing to replace a non-ad-hoc signature or entitlements in ($file)"
        }
    }
    {minos: $minos, id: ($ids | get -o 0), imports: $imports, signed: $signed}
}

# Resolve each dependency against the exact original file. A basename is
# permission to bundle it, never a search key for a substitute provider.
def plan [cfg: record, cpu: string] {
    mut pending = [($cfg.inputs | get $cpu)]
    mut images = []
    while ($pending | is-not-empty) {
        let file = $pending | first
        $pending = $pending | skip 1
        let main = $images | is-empty
        let kind = if $main { 'EXECUTE' } else { 'DYLIB' }
        let path = if $main { $"bin/($cfg.binary)" } else { $"lib/($file | path basename)" }
        let known = $images | where path == $path
        if ($known | is-not-empty) {
            if $known.0.file != $file { error make $"Conflicting inputs for ($path) — ($known.0.file) and ($file)" }
            continue
        }

        let before = inspect $file $cpu $kind $cfg.minimumMacOS
        let id = if not $main {
            let real = $file | path expand --strict
            if ($real | path dirname) != ($file | path dirname) or ($before.id | path expand) != $real {
                error make $"Library ID ($before.id) does not identify the expected file ($file)"
            }
            $"@rpath/($file | path basename)"
        }
        mut imports = []
        mut edits = if $main { [] } else { ['-id' $id] }
        for dep in $before.imports {
            if $dep =~ '^/usr/lib/lib[A-Za-z0-9._+-]+\.dylib$' {
                $imports = $imports | append $dep
                continue
            }
            let name = $dep | path basename
            if $dep !~ '^/nix/store/[a-z0-9]{32}-[A-Za-z0-9._+?=-]+/lib/[^/]+\.dylib$' or $name not-in $cfg.privateLibraries {
                error make $"Unapproved library ($dep) requested by ($file)"
            }
            let target = if $main { $"@loader_path/../lib/($name)" } else { $"@loader_path/($name)" }
            $pending = $pending | append $dep
            $imports = $imports | append $target
            $edits = $edits | append ['-change' $dep $target]
        }
        let expected = {minos: $before.minos, id: $id, imports: $imports, signed: true}
        $images = $images | append {file: $file, kind: $kind, path: $path, edits: $edits, expected: $expected}
    }
    let used = $images | skip 1 | each { get path | path basename } | sort
    if $used != ($cfg.privateLibraries | sort) {
        error make $"The ($cpu) dependencies ($used) differ from the approved list ($cfg.privateLibraries)"
    }
    $images | sort-by path
}

def main [config: path, out: path] {
    let cfg = open $config
    let cpus = [arm64 x86_64]
    # Check both dependency graphs before editing either. The Nix builder
    # owns this scratch directory and discards it on success or failure.
    let plans = $cpus | each {|cpu| plan $cfg $cpu } | flatten
    let report = $plans | group-by path | transpose path pair | each {|group|
        let path = $group.path
        let name = $path | path basename
        let dest = $out | path join $path
        mkdir ($dest | path dirname)
        for entry in ($group.pair | zip $cpus) {
            let image = $entry.0
            let staged = $entry.1
            run install '-m755' $image.file $staged | ignore
            if ($image.edits | is-not-empty) {
                run llvm-install-name-tool ...$image.edits $staged | ignore
            }
        }
        run llvm-lipo '-create' ...$cpus '-output' universal | ignore
        run rcodesign sign '--binary-identifier' $"local.unpatchelf.($name)" universal $dest | ignore
        run chmod '0755' $dest | ignore
        let slices = $group.pair | zip $cpus | each {|entry|
            let image = $entry.0
            let cpu = $entry.1
            run llvm-lipo $dest '-thin' $cpu '-output' signed | ignore
            let actual = inspect signed $cpu $image.kind $cfg.minimumMacOS
            if $actual != $image.expected {
                error make $"Unexpected signed ($cpu) load commands for ($path) — ($actual)"
            }
            $actual | merge {cpu: $cpu, input_sha256: (open --raw $image.file | hash sha256)}
        }
        {path: $path, sha256: (open --raw $dest | hash sha256), slices: $slices}
    }
    $report | to json --indent 2 | save ($out | path join 'relocation.json')
}
