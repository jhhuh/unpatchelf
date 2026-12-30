# Manifest schema 1

Each stage reads or emits a UTF-8 JSON object. Analysis describes the original files. Resolution retains the analysis and adds or replaces `resolution`. The JSON references existing files and carries no payload bytes. Treat it like a trusted build recipe.

## Required fields

| Key | Type | Meaning |
| --- | --- | --- |
| `schema_version` | integer | Exactly `1` |
| `arch` | string | `x86_64` or `aarch64`, shared by all binaries |
| `binaries` | nonempty array of objects | One entry per analyzed ELF. Single-file mode requires one entry |

Directory mode adds three required keys.

| Key | Type | Meaning |
| --- | --- | --- |
| `package` | object | Nonempty strings `name`, `version` and absolute `store_path` identifying the source directory |
| `closure` | array | Each dependency has a `store_path` string and a `provides` string array of SONAMEs or shared library basenames. Empty for local directories |
| `nix_store_refs` | array | Each finding has a relative `file` string and a `refs` string array of detected store references |

Each binary contains every key below. A nullable key must be present even when its value is JSON null.

| Key | Type | Meaning |
| --- | --- | --- |
| `path` | string | Basename for a file, or safe path relative to the directory. Absolute paths, empty components, `.` and `..` are invalid |
| `source` | string | Absolute path independent of the build directory. For a directory this equals `package.store_path` joined with `path` |
| `elf_type` | string | `EXEC` or `DYN`. PIE executables typically use `DYN` |
| `interpreter` | string or null | Original PT_INTERP if present |
| `soname` | string or null | Original DT_SONAME if present |
| `needed` | string array | Direct DT_NEEDED library names |
| `rpath` | string array | Original RPATH or RUNPATH entries in order |
| `glibc_version_needed` | dotted numeric string or null | Highest numeric GLIBC version needed by this file |
| `other_version_reqs` | string array | Other recorded symbol version requirements |

## Resolved fields

Build requires a `resolution` object with six common fields.

| Key | Type | Meaning |
| --- | --- | --- |
| `target` | string | Debian suite |
| `target_glibc_version` | string | Numeric upstream version from the target libc6 package |
| `interpreter` | string | Target dynamic loader for the architecture |
| `rpath` | string array | Ordered runtime search directories, joined with a colon when patching |
| `depends` | string array | Debian dependency expressions, empty when none are required |
| `closure_mapping` | array | Selected provider pairs with strings `nix` (store path) and `deb` (package name) |

The [library preview](debian-libraries.md) adds one optional field, `resolution.library`. When present it must equal the selected library's relative `binaries[].path`. Only this ELF and its SONAME link are packaged. In this mode `rpath` must be empty and the target `interpreter` is recorded for context. The builder adds no interpreter. Other resolutions require a nonempty `rpath`. Older builders that do not understand this field must not build a library plan.

For example, resolving the amd64 `libuphello` 1.0 output with `--library` adds this object.

```json
{
  "target": "bookworm",
  "target_glibc_version": "2.36",
  "interpreter": "/lib64/ld-linux-x86-64.so.2",
  "rpath": [],
  "depends": ["libc6 (>= 2.2.5)"],
  "closure_mapping": [
    {
      "nix": "/nix/store/jms7zxzm7w1whczwny5m3gkgdjghmi2r-glibc-2.42-51",
      "deb": "libc6"
    }
  ],
  "library": "lib/libuphello.so.1.0"
}
```

The client's `--provider` selection is recorded as a versioned dependency, e.g. `libuphello1 (>= 1.0)`. When the corresponding Nix provider is in the closure, its mapping stores the bare name `libuphello1`. Neither the provider archive path nor `--previous` is persisted. Supply the previous archive at build time for an upgrade.

## Complete single-file analysis

This example uses the pinned x86_64 Hello binary.

```json
{
  "schema_version": 1,
  "arch": "x86_64",
  "binaries": [
    {
      "path": "hello",
      "source": "/nix/store/10s5j3mfdg22k1597x580qrhprnzcjwb-hello-2.12.3/bin/hello",
      "elf_type": "DYN",
      "interpreter": "/nix/store/jms7zxzm7w1whczwny5m3gkgdjghmi2r-glibc-2.42-51/lib/ld-linux-x86-64.so.2",
      "soname": null,
      "needed": ["libc.so.6"],
      "rpath": ["/nix/store/jms7zxzm7w1whczwny5m3gkgdjghmi2r-glibc-2.42-51/lib"],
      "glibc_version_needed": "2.34",
      "other_version_reqs": []
    }
  ]
}
```

## Complete resolved directory

This example assumes a local copy of the same output at `/tmp/hello-2.12.3`. Its closure and mapping are empty. A direct store analysis also records dependencies, including the glibc output that provides `libc.so.6`.

```json
{
  "schema_version": 1,
  "package": {
    "name": "hello",
    "version": "2.12.3",
    "store_path": "/tmp/hello-2.12.3"
  },
  "arch": "x86_64",
  "binaries": [
    {
      "path": "bin/hello",
      "source": "/tmp/hello-2.12.3/bin/hello",
      "elf_type": "DYN",
      "interpreter": "/nix/store/jms7zxzm7w1whczwny5m3gkgdjghmi2r-glibc-2.42-51/lib/ld-linux-x86-64.so.2",
      "soname": null,
      "needed": ["libc.so.6"],
      "rpath": ["/nix/store/jms7zxzm7w1whczwny5m3gkgdjghmi2r-glibc-2.42-51/lib"],
      "glibc_version_needed": "2.34",
      "other_version_reqs": []
    }
  ],
  "closure": [],
  "nix_store_refs": [],
  "resolution": {
    "target": "bookworm",
    "target_glibc_version": "2.36",
    "interpreter": "/lib64/ld-linux-x86-64.so.2",
    "rpath": ["/usr/lib/x86_64-linux-gnu", "/usr/lib"],
    "depends": ["libc6 (>= 2.34)"],
    "closure_mapping": []
  }
}
```

## Migration

Prototype manifests omit the schema version and can contain only a basename for a single source. Regenerate them by running `analyze` on the original path and `resolve` for the target. Merely adding a version number leaves missing source and ELF information. Keep a GC root for store inputs needed later. If the input moves or changes, repeat both stages.
