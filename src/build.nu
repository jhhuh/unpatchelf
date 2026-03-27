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

    let staging = (^mktemp -d | str trim)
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
            glob $"($bin_dir)/*" | each { |f| ^cp -a $f $"($data_dir)/usr/bin/" }
        }

        # sbin/ -> usr/sbin/
        let sbin_dir = $"($src)/sbin"
        if ($sbin_dir | path exists) {
            mkdir $"($data_dir)/usr/sbin"
            glob $"($sbin_dir)/*" | each { |f| ^cp -a $f $"($data_dir)/usr/sbin/" }
        }

        # lib/*.so* -> usr/lib/<multiarch>/
        let lib_dir = $"($src)/lib"
        if ($lib_dir | path exists) {
            let so_files = glob $"($lib_dir)/*.so*"
            if ($so_files | is-not-empty) {
                mkdir $"($data_dir)/usr/lib/($multiarch)"
                $so_files | each { |f| ^cp -a $f $"($data_dir)/usr/lib/($multiarch)/" }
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

    # Patch ELF binaries
    let interp = $resolved.resolution.interpreter
    let rpath = ($resolved.resolution.rpath | str join ":")

    let elf_bins = (glob $"($data_dir)/usr/bin/*" | default [])
        | append (glob $"($data_dir)/usr/sbin/*" | default [])

    for bin in $elf_bins {
        # Only patch ELF files
        let magic = open $bin | bytes at 0..4
        if $magic == (0x[7f454c46]) {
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
    ^tar czf $"($staging)/control.tar.gz" -C $control_dir .
    ^tar czf $"($staging)/data.tar.gz" -C $data_dir .
    ^ar rc $out $"($staging)/debian-binary" $"($staging)/control.tar.gz" $"($staging)/data.tar.gz"

    # Clean up
    rm -rf $staging

    $out
}
