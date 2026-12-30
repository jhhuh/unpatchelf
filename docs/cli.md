# CLI reference

Follow the [quickstart](../README.md#install-and-try-it) to put the built CLI on PATH and set `$hello`. Run `unpatchelf --help`, `unpatchelf --version` or `unpatchelf <command> --help` for usage.

## Commands

| Command | Required input | Result |
| --- | --- | --- |
| `analyze` | One ELF file or output directory | [v1 manifest](manifest.md) with absolute source paths |
| `resolve` | Analyzed JSON and `--target` | JSON with a fresh `resolution` section |
| `build` | Resolved JSON, original files and package metadata | A Debian archive. No network access |
| `package` | File or directory, `--target` and package metadata | All three stages, writing only the archive |

The following single-file example works across directories. Begin in the checkout with the quickstart environment.

```sh
unpatchelf analyze "$hello/bin/hello" -o binary.json
unpatchelf resolve binary.json -t bookworm > binary-resolved.json
mkdir -p packages
(cd packages && unpatchelf build ../binary-resolved.json --name hello --version 2.12.3 -o hello.deb)
nix develop -c cmp packages/hello.deb single.deb
```

## Options

| Option | Commands | Meaning |
| --- | --- | --- |
| `--output`, `-o` | All | Write or replace the given file. The parent directory must exist |
| `--name`, `--version` | analyze, build, package | Override directory metadata. For a single file supply **both** to build or package |
| `--target`, `-t` | resolve, package | Required Debian suite, tested with `bookworm` |
| `--mirror` | resolve, package | Debian archive root. Defaults to `https://deb.debian.org/debian` |
| `--refresh` | resolve, package | Fetch a new pair of indexes even if the cache is fresh |
| `--ignore-nix-refs` | resolve, package | Warn on stderr and leave non-ELF references untouched |
| `--library` | resolve, package | Select one versioned shared library and emit a Debian runtime library package |
| `--provider FILE.deb` | resolve, package | Use a trusted local runtime library package for one required SONAME |
| `--previous FILE.deb` | build, package | Check a library upgrade against the earlier package's symbol history |
| `--description` | build, package | One-line synopsis. Defaults to “Package converted from Nix by unpatchelf” |

Without `-o`, analyze and resolve write one JSON document to stdout. The archive defaults to `<name>_<version>_<deb-arch>.deb` in the working directory. Build and package report the output path on stderr. Diagnostics, warnings and download messages also go to stderr. Success exits zero. Invalid arguments, analysis errors, failed resolution or failed archive construction exit nonzero.

Keep outputs outside the input tree. The CLI refuses to write over a listed ELF source, including through a hard link. It also protects a supplied provider or previous package from the default archive name. Shell redirection such as `analyze file > file` can truncate the input before the CLI starts.

A directory named `<store-hash>-my-tool-1.2` yields `my-tool` and `1.2`. The last hyphen before a digit is the boundary. The fallback version is `0`. Override ambiguous names such as `tool-1.2-3` and names with uppercase characters. A single-file analysis stores no package metadata.

## Runtime libraries

See the [worked library upgrade](debian-libraries.md). In library mode a directory's default package name comes from the SONAME. Use `--name` at build or package time to override it. For a single library file supply both metadata flags. `--library` selects a smaller payload during resolution, so development files such as `.la` archives can remain in the original output. Passing `--provider` changes the dependency, leaving the provider and client in separate archives. Pass `--previous` only when building a new release of the same library.

## Mirrors and cache

Supply the root above `dists/` as an HTTPS, HTTP or `file://` URL. Use a trusted mirror. The converter verifies gzip integrity and uses TLS by default. It does not verify signed Debian Release metadata. The resolver reads these two files.

- `dists/<suite>/main/Contents-<arch>.gz`
- `dists/<suite>/main/binary-<arch>/Packages.gz`

The cache lives at `$XDG_CACHE_HOME/unpatchelf/<mirror-hash>/<suite>/<arch>/` with `~/.cache` as the default cache root. The mirror key is SHA-256 of the URL without trailing slashes. Either file reaching seven days triggers a refresh of both. Downloads use scratch space on the same filesystem. A failed refresh returns an error and retains the previous pair.

## Troubleshooting

| Symptom | Action |
| --- | --- |
| Missing or unsupported schema version | Rerun analyze and resolve, as described in [migration](manifest.md#migration) |
| No ELF, malformed ELF or mixed architectures | Supply an intact single executable or one single-architecture output |
| Missing source or unsupported payload location | Restore the exact output or rerun analysis. See the [layout](architecture.md#payload-layout) |
| Store references in a wrapper | Rebuild without the wrapper or inspect the named files before using the warning override |
| ELF retains Nix references | Inspect the surviving path and test the corresponding feature. Single-file Hello omits the catalogs. Use the full Nix output for translations |
| Expected one shared library | Select the versioned file explicitly. Check `readelf -Wd` for a supported SONAME |
| Removed exports | Check the previous archive and ABI. Restore compatible symbols or give a breaking library a new SONAME and update consumers |
| A binary needs a newer glibc | Rebuild for an older ABI or choose a compatible target. Editing the declared dependency cannot change its symbols |
| Unresolved SONAME | Check the suite, architecture and library availability in Debian main. Refresh stale indexes |
| Refresh fails | Check the mirror URL and gzip data. Use a local Linux filesystem supporting atomic directory exchange for the cache |
| Invalid Debian metadata | Supply a lowercase package name, a Debian version starting with a digit and a one-line description |
| Runtime failure after installation | Inspect plugins, interpreter, data paths and non-glibc ABI tags. Test in a disposable target system |
