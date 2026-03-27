#!/usr/bin/env nu
# unpatchelf — retargetable Nix package converter

use analyze.nu *
use resolve.nu *
use build.nu *
use contents.nu *
use arch.nu *

def main [] {
    print "unpatchelf — convert Nix packages for other platforms"
    print ""
    print "Commands:"
    print "  unpatchelf analyze <path>               Analyze an ELF binary or Nix store path"
    print "  unpatchelf resolve <manifest> --target   Resolve deps against target release"
    print "  unpatchelf build <manifest>              Build .deb from resolved manifest"
    print "  unpatchelf package <path> --target       All-in-one: analyze + resolve + build"
}

def "main analyze" [
    path: string,          # ELF file or Nix store path
    --name: string,        # override package name
    --version: string,     # override package version
    --output (-o): string, # output manifest path (default: stdout)
] {
    let is_store_path = ($path | str starts-with "/nix/store/")
    let manifest = if $is_store_path {
        analyze-derivation $path --name $name --version $version
    } else {
        analyze-binary $path
    }

    let json = ($manifest | to json --indent 2)
    if ($output | is-not-empty) {
        $json | save --force $output
        print $"Manifest written to ($output)"
    } else {
        print $json
    }
}

def "main resolve" [
    manifest_path: string,   # path to manifest JSON
    --target (-t): string,   # Debian/Ubuntu release (e.g., bookworm)
    --mirror: string = "http://deb.debian.org/debian",
    --refresh,               # force re-download of index files
    --ignore-nix-refs,       # downgrade nix store ref errors to warnings
    --output (-o): string,   # output path (default: stdout)
] {
    if ($target | is-empty) {
        error make { msg: "--target is required (e.g., --target bookworm)" }
    }

    let manifest = (open $manifest_path)
    let da = (deb-arch $manifest.arch)

    # Fetch/cache indexes
    let indexes = (fetch-indexes $target $da --mirror $mirror --refresh=$refresh)

    let contents = (open $indexes.contents_file | gunzip-if-needed | parse-contents)
    let packages = (open $indexes.packages_file | gunzip-if-needed | parse-packages)

    let resolved = (resolve-manifest $manifest $contents $packages $target --ignore-nix-refs=$ignore_nix_refs)

    let json = ($resolved | to json --indent 2)
    if ($output | is-not-empty) {
        $json | save --force $output
        print $"Resolved manifest written to ($output)"
    } else {
        print $json
    }
}

def "main build" [
    manifest_path: string,    # path to resolved manifest JSON
    --name: string,
    --version: string,
    --output (-o): string,
    --description: string = "Package converted from Nix by unpatchelf",
] {
    let resolved = (open $manifest_path)
    let out = (build-deb $resolved --name $name --version $version --output $output --description $description)
    print $"Built: ($out)"
}

def "main package" [
    path: string,           # Nix store path or ELF binary
    --target (-t): string,  # target release (e.g., bookworm)
    --name: string,
    --version: string,
    --output (-o): string,
    --mirror: string = "http://deb.debian.org/debian",
    --refresh,
    --ignore-nix-refs,
    --description: string = "Package converted from Nix by unpatchelf",
] {
    if ($target | is-empty) {
        error make { msg: "--target is required (e.g., --target bookworm)" }
    }

    print "Phase 1: Analyzing..."
    let is_store_path = ($path | str starts-with "/nix/store/")
    let manifest = if $is_store_path {
        analyze-derivation $path --name $name --version $version
    } else {
        analyze-binary $path
    }

    print "Phase 2: Resolving..."
    let da = (deb-arch $manifest.arch)
    let indexes = (fetch-indexes $target $da --mirror $mirror --refresh=$refresh)
    let contents = (open $indexes.contents_file | gunzip-if-needed | parse-contents)
    let packages = (open $indexes.packages_file | gunzip-if-needed | parse-packages)
    let resolved = (resolve-manifest $manifest $contents $packages $target --ignore-nix-refs=$ignore_nix_refs)

    print "Phase 3: Building..."
    let out = (build-deb $resolved --name $name --version $version --output $output --description $description)
    print $"Done! Built: ($out)"
}

# Helper to handle both plain text and gzipped files
def gunzip-if-needed []: any -> string {
    let input = $in
    if ($input | describe) == "string" {
        $input
    } else {
        # Binary data — try to decompress
        $input | decode utf-8
    }
}
