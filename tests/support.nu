use std assert

export def expect-error [action: closure, message: string] {
    let error = try { do $action | ignore; null } catch {|e| $e.rendered }
    assert ($error != null) $"Expected error containing '($message)'"
    assert ($error | str contains $message) $"Expected '($message)' in ($error)"
}

# Exercise the flake package in an unrelated working directory with no tools
# inherited from the dev shell. Keep NIX_STATE_DIR for the offline check.
export def cli [args: list<string>, --fails] {
    let result = with-env {PATH: ["/no-host-tools"]} { ^$env.UNPATCHELF ...$args | complete }
    if $fails {
        assert ($result.exit_code != 0) $"Expected ($args) to fail"
    } else {
        assert equal $result.exit_code 0 $result.stderr
    }
    $result
}

# Keep tests independent, including the cache and the builder's scratch area.
export def with-workspace [action: closure] {
    let work = mktemp -d -t 'unpatchelf-test.XXXXXXXX'
    try {
        with-env {XDG_CACHE_HOME: ($work | path join cache), TMPDIR: $work, SOURCE_DATE_EPOCH: '1700000000'} {
            do $action $work
        }
    } catch {|err|
        rm -rf $work
        error make $err
    }
    rm -rf $work
}
