#!/usr/bin/env nu
use analyze.nu analyze-input
use resolve.nu resolve-target
use build.nu *
use manifest.nu read-manifest

const MIRROR = "https://deb.debian.org/debian"
const DESCRIPTION = "Package converted from Nix by unpatchelf"

# Convert Nix executables and runtime libraries to Debian packages.
#
# Commands
#   analyze <input>                  Inspect a file or output directory
#   resolve <manifest> -t bookworm   Resolve Debian dependencies
#   build <resolved> -o file.deb     Assemble a Debian package
#   package <input> -t bookworm      Run all three stages
#
# Use unpatchelf <command> --help for flags or unpatchelf --version for the release.
def main [--version] {
    if $version { print "unpatchelf 0.1.0" } else {
        help main | split row "Usage:" | first | str trim
    }
}

def emit-manifest [manifest: record, output: any] {
    let json = $manifest | to json --indent 2
    if $output == null { print $json; return }
    for source in $manifest.binaries.source { protect-input $output $source "source file" }
    $json | save --force $output
}

def require-target [target: any] {
    if ($target | is-empty) { error make "Supply --target bookworm or another Debian suite" }
}

# Inspect one ELF or a Nix output directory and emit a version 1 manifest.
def "main analyze" [
    path: string,           # ELF file or output directory
    --name: string,         # Override directory package name
    --version: string,      # Override directory package version
    --output (-o): string,  # Write JSON to this file instead of stdout
] {
    let manifest = analyze-input $path --name $name --version $version
    emit-manifest $manifest $output
}

# Resolve an analyzed manifest against Debian main and emit JSON.
def "main resolve" [
    manifest_path: string,        # Analyzed JSON manifest
    --target (-t): string,        # Debian suite (required, e.g. bookworm)
    --mirror: string = $MIRROR,   # Debian archive base URL
    --refresh,                    # Refresh both compressed indexes
    --ignore-nix-refs,            # Warn about non-ELF store references and continue
    --library,                    # Select a single public runtime shared library
    --provider: string,           # Use one local library .deb for a required SONAME
    --output (-o): string,        # Write JSON to this file instead of stdout
] {
    require-target $target
    protect-input $output $provider "provider package"
    let manifest = read-manifest $manifest_path
    let resolved = resolve-target $manifest $target $mirror --refresh=$refresh --ignore-nix-refs=$ignore_nix_refs --library=$library --provider $provider
    emit-manifest $resolved $output
}

# Build a .deb from a resolved manifest and the original source files.
def "main build" [
    manifest_path: string,                 # Resolved JSON manifest
    --name: string,                        # Debian package name (required for one file)
    --version: string,                     # Debian version (required for one file)
    --output (-o): string,                 # Destination .deb
    --description: string = $DESCRIPTION,  # One-line package description
    --previous: string,                    # Older library .deb for symbol checks
] {
    let manifest = read-manifest $manifest_path
    let out = build-deb $manifest --name $name --version $version --output $output --description $description --previous $previous --preserve [$manifest_path]
    print --stderr $"Built ($out)"
}

# Analyze, resolve and build a .deb in one command.
def "main package" [
    path: string,                          # ELF file or output directory
    --target (-t): string,                 # Debian suite (required, e.g. bookworm)
    --name: string,                        # Debian package name (required for one file)
    --version: string,                     # Debian version (required for one file)
    --output (-o): string,                 # Destination .deb
    --mirror: string = $MIRROR,            # Debian archive base URL
    --refresh,                             # Refresh both compressed indexes
    --ignore-nix-refs,                     # Warn about non-ELF store references and continue
    --description: string = $DESCRIPTION,  # One-line package description
    --library,                             # Build a runtime library .deb
    --provider: string,                    # Local library .deb for a required SONAME
    --previous: string,                    # Older library .deb for symbol checks
] {
    require-target $target
    let manifest = analyze-input $path --name $name --version $version
    check-metadata $manifest $name $version
    let resolved = resolve-target $manifest $target $mirror --refresh=$refresh --ignore-nix-refs=$ignore_nix_refs --library=$library --provider $provider
    let out = build-deb $resolved --name $name --version $version --output $output --description $description --previous $previous --preserve ([$provider] | compact)
    print --stderr $"Built ($out)"
}
