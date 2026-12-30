# What did a successful shell script establish?

The [Debian generation lab](debian-system.md) produced a useful counterexample. The guest started systemd, ran OpenSSH, offered the expected host key and passed its initial checks. An actual login then failed. The error came from PAM, the authentication framework used by Debian's SSH server. Its shared configuration files were missing.

This note separates three questions that arise when turning a Debian installation into a Nix generation.

1. **Control flow.** Under the selected shell's rules, which commands run and what status reaches the caller?
2. **Effects.** Given the starting filesystem and selected helpers, which files, accounts and units can change? What survives a failed command?
3. **Service behavior.** Can a client use the resulting system in the way that matters?

Each question needs its own evidence. A shell interpreter can settle some of the first question without knowing how Debian implements authentication. A boot test can find a missing effect without understanding every branch of a maintainer script.

## A check that can silently pass

An early version of [the guest verifier](../debian/verify.sh) checked the persistent directory in a single command list.

```sh
set -e
test -d /etc/ssh && test ! -L /etc/ssh && test -w /etc/ssh
echo "continuing"
```

Imagine a symbolic link to an existing writable directory. The first test follows the link and succeeds. The second sees the link and fails. The third is skipped. The list returns a nonzero status, yet the script can print `continuing` and exit successfully. In [Debian's dash](https://manpages.debian.org/trixie/dash/dash.1.en.html), the shell treats the left side of `&&` as a condition. The `-e` option leaves that failure to the command list.

Reproduce the distinction without touching the machine's SSH configuration. The outer shell launches two fresh interpreters so its own conditional cannot change how the inner scripts handle errors.

```sh
nix develop .#debian-system -c dash -eu <<'SH'
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/real"
ln -s real "$work/link"

dash -ec '
    test -d "$1" && test ! -L "$1" && test -w "$1"
    echo "chain continued"
' check "$work/link"

if dash -ec '
    test -d "$1"
    test ! -L "$1"
    test -w "$1"
' check "$work/link"
then
    echo "unexpected acceptance" >&2
    exit 1
fi
echo "separate assertions rejected the symlink"
SH
```

The verifier now uses separate assertions. It also requires the expected filesystem type. The stronger test still depends on the surrounding context. Moving the checks into a function used as an `if` condition would require reviewing the error handling again.

## A helper can decline the requested change

Debian's OpenSSH PAM service file includes `common-auth`, `common-account`, `common-session` and `common-password`. The `libpam-runtime` package supplies templates and a helper. A normal installation also gives that helper debconf data from the control archive.

During the experiment a call to `pam-auth-update --package` reported local modifications, returned successfully and left the required files absent. The machine reached the SSH handshake. The next connection failed while reading `/etc/pam.d/common-auth`. The [helper's documented behavior](https://manpages.debian.org/trixie/libpam-runtime/pam-auth-update.8.en.html) includes preserving local configuration. Simply checking the return code left two outcomes indistinguishable to the caller.

We modeled a narrower operation, **initialize the shared policy on a fresh machine**, with explicit checks.

| Part of the operation | Evidence in the lab |
| --- | --- |
| Inputs | The generation selects Debian's PAM profiles, templates and helper. [Composition](../debian/compose.py) exposes the matching control archive's debconf templates. |
| Preconditions | A fresh writable overlay. No existing `/etc/pam.d/common-*` entry, including a dangling symlink. |
| Action | The [guest startup script](../debian/start.sh) invokes Debian's first-install options without prompting. |
| Local postcondition | All five common files exist and are nonempty before systemd starts. |
| Independent reference | A [separate dpkg guest](../debian/lifecycle.sh) installs the same packages and records SHA-256 for each common file. The [runner](../debian/rollback.sh) compares these to the five files on each boot. |
| Consumer observation | With PAM enabled, a non-root account authenticates with a disposable key, runs `id` and reads the active generation's policy over SSH. |
| Failure behavior | A conflict stops activation before the helper runs. A failed or incomplete generation of the policy aborts boot. The temporary overlay is discarded. |

The precondition justifies the first-install options only on this fresh overlay. An upgrade of a persistent, locally edited policy requires a different operation. File equality covers the particular profiles and versions chosen here. A remote command over loopback exercises one session path. It leaves interactive terminals, external directories and other authentication methods untested.

## Read the evidence

Run these commands from the repository root on x86_64 Linux. They inspect the actual package control file without executing its maintainer script.

```sh
nix build .#debian-system -o result-debian-system
nix develop .#debian-system -c bash -euo pipefail <<'SH'
plan=result-debian-system/generation-a/plan.json
manifest=$(jq -er '.packages["libpam-runtime"].manifest' "$plan")
control=$(jq -er '.outputs.control' "$manifest/manifest.json")
grep -nE 'force=|pam-auth-update' "$control/postinst"
jq '.paths["/var/lib/dpkg/info/libpam-runtime.templates"]' "$plan"
jq '.pam_sha256' result-debian-system/lifecycle.json
SH
nix run .#debian-rollback
```

Compare this case with [OpenSSH removal and purge](debian-system.md#compare-debians-installation-effects). The reference machine preserved host keys and an enablement record after removal even though the daemon was absent. Purge removed the keys, account and registration while leaving the local drop-in alone. These observations give three distinct lifetime rules for the package, host identity and local configuration.

## What a future checker could establish

A useful first checker could restrict its input to a few reviewed operations in a particular version of a script. Each rule would record the source location, the argument vector after expansion, the state it reads, its possible writes and the exit conditions. A rule for a helper must allow successful no-ops where the helper permits them. The checker should also account for partial changes before failure.

For example, an accepted rule for creating a link would need to distinguish an absent path, an existing managed link to the expected target, an altered link and a local file. The first two cases can safely converge on the requested link. The other two must stop before any earlier managed link is removed. [The state tests](../debian/test_policy.py) already exercise this property for the Python implementation, including a dangling link to an old generation.

A shell translation would have to preserve those branches and account for quoting, expansion, redirections, conditional status handling and cleanup traps. An unknown helper or unhandled construct should produce a review item with its location. Tests against disposable Debian installations can disprove a proposed rule. Passing those tests provides evidence for the observed cases and leaves unexamined branches open.

The current implementation contains reviewed activation steps and executable checks. General shell type inference, automated extraction of effects and a proof of equivalence remain separate research projects.
