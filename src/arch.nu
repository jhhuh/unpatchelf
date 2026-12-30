const ARCH_TABLE = [
    [arch, interpreter, multiarch, deb_arch, readelf_machine];
    [x86_64, "/lib64/ld-linux-x86-64.so.2", "x86_64-linux-gnu", amd64, "Advanced Micro Devices X86-64"]
    [aarch64, "/lib/ld-linux-aarch64.so.1", "aarch64-linux-gnu", arm64, AArch64]
]

def architecture [name: string] {
    let match = $ARCH_TABLE | where arch == $name
    if ($match | is-empty) { error make $"Unsupported architecture '($name)'. Expected x86_64 or aarch64." }
    $match | first
}

export def interpreter-path [arch: string] { (architecture $arch).interpreter }
export def multiarch-tuple [arch: string] { (architecture $arch).multiarch }
export def deb-arch [arch: string] { (architecture $arch).deb_arch }

export def readelf-machine-to-arch [machine: string] {
    let match = $ARCH_TABLE | where readelf_machine == $machine
    if ($match | is-empty) { error make $"Unsupported ELF machine '($machine)'. Expected x86_64 or aarch64." }
    $match | first | get arch
}
