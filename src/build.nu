use arch.nu *

export def generate-control [
    name: string,
    version: string,
    architecture: string,
    depends: list<string>,
    description: string
]: nothing -> string {
    let deps = ($depends | str join ", ")
    [
        $"Package: ($name)"
        $"Version: ($version)"
        $"Architecture: ($architecture)"
        "Maintainer: unpatchelf <unpatchelf@generated>"
        $"Description: ($description)"
        $"Depends: ($deps)"
        ""
    ] | str join "\n"
}

export def build-deb [
    resolved: record,
    --name: string,
    --version: string,
    --output: string,
    --description: string = "Package built by unpatchelf"
] {
    # Determine package name and version
    let pkg_name = if ($name | is-not-empty) {
        $name
    } else {
        $resolved.package.name
    }
    let pkg_version = if ($version | is-not-empty) {
        $version
    } else {
        $resolved.package.version
    }

    let arch = $resolved.arch
    let deb_architecture = deb-arch $arch
    let multiarch = multiarch-tuple $arch

    let staging_id = (random chars --length 12)
    let staging = $"/tmp/unpatchelf-($staging_id)"
    mkdir $staging
    let data_dir = $"($staging)/data"
    let control_dir = $"($staging)/control"

    mkdir $data_dir $control_dir

    # Copy files to staging with FHS layout
    let has_package = ($resolved | get -o package | default null) != null
    let store_path = if $has_package { $resolved.package | get -o store_path | default null } else { null }

    if $store_path != null and ($store_path | path exists) {
        # Mode 2: map from store path
        let src = $store_path

        # bin/ -> usr/bin/
        let bin_dir = $"($src)/bin"
        if ($bin_dir | path exists) {
            mkdir $"($data_dir)/usr/bin"
            glob $"($bin_dir)/*" | each { |f| ^cp -a $f $"($data_dir)/usr/bin/"; null } | ignore
        }

        # sbin/ -> usr/sbin/
        let sbin_dir = $"($src)/sbin"
        if ($sbin_dir | path exists) {
            mkdir $"($data_dir)/usr/sbin"
            glob $"($sbin_dir)/*" | each { |f| ^cp -a $f $"($data_dir)/usr/sbin/"; null } | ignore
        }

        # lib/*.so* -> usr/lib/<multiarch>/
        let lib_dir = $"($src)/lib"
        if ($lib_dir | path exists) {
            let so_files = glob $"($lib_dir)/*.so*"
            if ($so_files | is-not-empty) {
                mkdir $"($data_dir)/usr/lib/($multiarch)"
                $so_files | each { |f| ^cp -a $f $"($data_dir)/usr/lib/($multiarch)/"; null } | ignore
            }
        }

        # share/ -> usr/share/
        let share_dir = $"($src)/share"
        if ($share_dir | path exists) {
            mkdir $"($data_dir)/usr/share"
            ^cp -a $share_dir $"($data_dir)/usr/"
        }

        # include/ -> usr/include/
        let include_dir = $"($src)/include"
        if ($include_dir | path exists) {
            mkdir $"($data_dir)/usr/include"
            ^cp -a $include_dir $"($data_dir)/usr/"
        }
    } else {
        # Mode 1: place binaries into usr/bin/
        mkdir $"($data_dir)/usr/bin"
        for b in $resolved.binaries {
            let src_path = $b.path
            if ($src_path | path exists) {
                ^cp -a $src_path $"($data_dir)/usr/bin/"
            }
        }
    }

    # Make copied files writable (Nix store files are read-only)
    ^chmod -R u+w $data_dir

    # Patch ELF binaries
    let interp = $resolved.resolution.interpreter
    let rpath = ($resolved.resolution.rpath | str join ":")

    let bin_files = (glob $"($data_dir)/usr/bin/*" | default [])
    let sbin_files = (glob $"($data_dir)/usr/sbin/*" | default [])
    let elf_bins = ($bin_files | append $sbin_files)

    for bin in $elf_bins {
        # Only patch ELF files
        let magic = (open $bin --raw | bytes at 0..3)
        if $magic == (0x[7f 45 4c 46]) {
            ^patchelf --set-interpreter $interp $bin
            ^patchelf --set-rpath $rpath $bin
        }
    }

    # Generate control file
    let control_content = generate-control $pkg_name $pkg_version $deb_architecture $resolved.resolution.depends $description
    $control_content | save --force $"($control_dir)/control"

    # Assemble .deb
    let out = if ($output | is-not-empty) { $output } else { $"($pkg_name)_($pkg_version)_($deb_architecture).deb" }

    "2.0\n" | save --force $"($staging)/debian-binary"
    # Build tar archives and .deb via a single shell command
    # This avoids Nushell variable scoping issues with external commands
    let assemble_script = $"
tar czf '($staging)/control.tar.gz' -C '($control_dir)' . &&
tar czf '($staging)/data.tar.gz' -C '($data_dir)' . &&
ar rc '($out)' '($staging)/debian-binary' '($staging)/control.tar.gz' '($staging)/data.tar.gz'
"
    ^bash -c $assemble_script

    # Clean up (chmod first since Nix store files are read-only)
    ^chmod -R u+w $staging
    rm -rf $staging

    $out
}
