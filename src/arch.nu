const ARCH_TABLE = [
    [arch, interpreter, multiarch, deb_arch, readelf_machine];
    [x86_64, "/lib64/ld-linux-x86-64.so.2", "x86_64-linux-gnu", amd64, "Advanced Micro Devices X86-64"]
    [aarch64, "/lib/ld-linux-aarch64.so.1", "aarch64-linux-gnu", arm64, AArch64]
]

export def interpreter-path [arch: string]: nothing -> string {
    $ARCH_TABLE | where arch == $arch | get interpreter | first
}

export def multiarch-tuple [arch: string]: nothing -> string {
    $ARCH_TABLE | where arch == $arch | get multiarch | first
}

export def readelf-machine-to-arch [machine: string]: nothing -> string {
    $ARCH_TABLE | where readelf_machine == $machine | get arch | first
}

export def deb-arch [arch: string]: nothing -> string {
    $ARCH_TABLE | where arch == $arch | get deb_arch | first
}
