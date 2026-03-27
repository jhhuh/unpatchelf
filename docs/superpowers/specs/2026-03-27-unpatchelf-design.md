# unpatchelf Design Spec

## Vision

Design a **retargetable binary archive format** that captures build outputs without baking in runtime paths, so that dependency resolution happens at installation time for any target platform.

`unpatchelf` is the discovery vehicle: a concrete Nix-to-`.deb` conversion tool whose intermediate manifest evolves into the specification for this format. The boundary between "what was built" (distro-independent) and "how it links" (target-specific) defines the format's contract.

## Strategy

Build a working Nix → `.deb` converter to iteratively discover what the retargetable format needs to carry. Each new target (Debian, RPM, Alpine/musl, NixOS) stress-tests whether the format captures enough.

## Language & Runtime

- **Nushell** scripts — structured data handling, reliable scripting, single binary runtime
- External tools: `patchelf`, `readelf` (from `binutils`). Note: `readelf` text output format is not a stable interface across binutils versions. We pin binutils via the Nix flake to avoid surprises. If this becomes fragile, a future option is switching to `llvm-readelf` or parsing ELF directly.
- Packaged as a **Nix flake**

## Two Modes

### Mode 1: Single Binary

- Input: one ELF file
- No Nix context — reads the binary's headers directly
- Use case: quick inspection, debugging, non-Nix ELF files
- Can feed into `resolve` and `build` — produces a manifest without `closure` or `package` fields
- User must supply `--name` and `--version` for `.deb` generation, or use analyze-only for inspection

### Mode 2: Derivation

- Input: a Nix store path (derivation output)
- Uses `nix-store -qR` for the full runtime closure
- Maps Nix deps → target platform deps at the package level
- Produces a `.deb` (or other target format)
- Package name/version: parse store path basename using Nix convention (`<hash>-<name>-<version>`), split on last hyphen-followed-by-digit boundary. Allow `--name`/`--version` overrides.

Mode 1 is a building block that Mode 2 uses internally.

## Three Phases

### Phase 1: `analyze`

Produces a distro-independent manifest.

**Mode 1 (single binary):**
1. Check ELF magic bytes (`\x7fELF`)
2. Run `readelf -d` → extract `DT_NEEDED`, `DT_RPATH`/`DT_RUNPATH`
3. Run `readelf -l` → extract `PT_INTERP`
4. Parse `DT_VERNEED` → extract all `GLIBC_*` version tags, take the maximum as `glibc_version_needed`. Non-glibc version tags (e.g., `GCC_3.0`, `CXXABI_1.3`) are recorded separately in `other_version_reqs` for future ABI compatibility checks.

**Mode 2 (derivation):**
1. Run `nix-store -qR <store-path>` → full runtime closure
2. For each store path in closure, scan ELFs for sonames it **provides**
3. For the top-level package, scan ELFs for what it **needs**
4. Match needed sonames → providing store path
5. Scan non-ELF files for `/nix/store/` string references

**Output:** JSON manifest (see Manifest Format below)

### Phase 2: `resolve`

Adds target-specific resolution to the manifest.

**Input:** manifest + `--target <release>` (e.g., `bookworm`, `jammy`)

**Steps:**
1. Download/cache `Contents-<arch>.gz` for the target release from Debian mirror
2. Parse into lookup table: file path → package name. For soname lookup, search for paths matching `*/lib*/<soname>` (e.g., `usr/lib/x86_64-linux-gnu/libc.so.6`), matching by basename. Note: symlinks may or may not appear in Contents — if a soname isn't found, also search for the full versioned name (e.g., `libc-2.36.so`)
3. For each soname in `needed`, find the providing Debian package
4. Look up target release's glibc version (from `libc6` package version in `Packages.gz` index)
5. **Hard fail** if binary's `glibc_version_needed` > target's glibc version
6. **Fail** if non-ELF Nix store references exist (list offending files)
7. When multiple packages provide same soname, prefer the package whose path is under the standard multiarch directory for the target architecture (e.g., `usr/lib/x86_64-linux-gnu/`)

**Output:** resolved manifest with `resolution` section added

### Phase 3: `build`

Produces the target package.

**Input:** resolved manifest

**Steps:**
1. Copy files from Nix store path to staging directory with FHS layout:
   - `bin/` → `usr/bin/`
   - `sbin/` → `usr/sbin/`
   - `lib/` → `usr/lib/<multiarch-tuple>/`
   - `share/` → `usr/share/`
   - `etc/` → `etc/`
   - `include/` → `usr/include/` (for library packages)
2. Run `patchelf --set-interpreter` with FHS interpreter path
3. Run `patchelf --set-rpath` with FHS library paths (colon-separated, e.g., `/usr/lib/x86_64-linux-gnu:/usr/lib`)
4. Generate `control` file (`Package`, `Version`, `Architecture`, `Depends`)
5. Assemble `.deb`: `ar` archive containing `debian-binary` + `control.tar.gz` + `data.tar.gz`

### Convenience Command

```
unpatchelf package <store-path> --target bookworm
```

Runs all three phases in sequence.

## Manifest Format

The manifest is the prototype of the retargetable archive format. It separates build facts from target-specific resolution.

### Mode 1 manifest (single binary, no Nix context):

```json
{
  "arch": "x86_64",
  "binaries": [
    {
      "path": "rg",
      "interpreter": "/nix/store/yyy-glibc-2.35/lib/ld-linux-x86-64.so.2",
      "needed": ["libgcc_s.so.1", "libm.so.6", "libc.so.6"],
      "rpath": ["/nix/store/yyy-glibc-2.35/lib", "/nix/store/zzz-gcc/lib"],
      "glibc_version_needed": "2.35",
      "other_version_reqs": ["GCC_3.0"]
    }
  ]
}
```

No `package`, `closure`, or `nix_store_refs` fields. Can still feed into `resolve`/`build` if `--name` and `--version` are supplied.

### Mode 2 manifest (derivation, distro-independent):

```json
{
  "package": {
    "name": "ripgrep",
    "version": "14.1.0",
    "store_path": "/nix/store/xxx-ripgrep-14.1.0"
  },
  "arch": "x86_64",
  "binaries": [
    {
      "path": "bin/rg",
      "interpreter": "/nix/store/yyy-glibc-2.38/lib/ld-linux-x86-64.so.2",
      "needed": ["libgcc_s.so.1", "libm.so.6", "libc.so.6"],
      "rpath": ["/nix/store/yyy-glibc-2.38/lib", "/nix/store/zzz-gcc/lib"],
      "glibc_version_needed": "2.35",
      "other_version_reqs": ["GCC_3.0", "CXXABI_1.3"]
    }
  ],
  "closure": [
    {
      "store_path": "/nix/store/yyy-glibc-2.38",
      "provides": ["libc.so.6", "libm.so.6", "libpthread.so.0"]
    },
    {
      "store_path": "/nix/store/zzz-gcc-13.2",
      "provides": ["libgcc_s.so.1"]
    }
  ],
  "nix_store_refs": [
    {"file": "bin/some-wrapper.sh", "refs": ["/nix/store/aaa-bash-5.2"]}
  ]
}
```

### After `resolve` (target-specific section added):

```json
{
  "resolution": {
    "target": "bookworm",
    "target_glibc_version": "2.36",
    "interpreter": "/lib64/ld-linux-x86-64.so.2",
    "rpath": ["/usr/lib/x86_64-linux-gnu", "/usr/lib"],
    "depends": [
      "libc6 (>= 2.36)",
      "libgcc-s1"
    ],
    "closure_mapping": [
      {
        "nix": "/nix/store/yyy-glibc-2.38",
        "deb": "libc6"
      },
      {
        "nix": "/nix/store/zzz-gcc-13.2",
        "deb": "libgcc-s1"
      }
    ]
  }
}
```

## Architecture Support

- **Initial:** `x86_64`, `aarch64`
- Interpreter paths hardcoded per architecture:
  - `x86_64` → `/lib64/ld-linux-x86-64.so.2`
  - `aarch64` → `/lib/ld-linux-aarch64.so.1`

## Error Handling

| Condition | Behavior |
|-----------|----------|
| glibc version mismatch | Hard fail with version comparison |
| Non-ELF files with Nix store refs | Fail with listing of offending files |
| Soname not found in Contents index | Fail with unresolved soname |
| Not an ELF file (Mode 1) | Fail with clear message |

## Future Work

- **Library packaging** (shared libraries as `.deb`) with `dh_makeshlibs` integration
- **Nix build hook** to produce clean outputs without wrapper scripts
- **Retargetable archive format** — formalize the manifest into a standalone format spec
- **musl/Alpine support** — different interpreter, different resolution
- **RPM target** — add an RPM resolver alongside the Debian one
- **GUI applications** — `.desktop` files, icon themes, GTK/Qt conventions
- **Service packaging** — systemd units, config files
