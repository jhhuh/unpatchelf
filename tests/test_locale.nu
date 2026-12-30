use std assert
use support.nu *
use ../src/locale.nu *

with-workspace {|tmp|
    let catalog = $tmp | path join usr/share/locale/fr/LC_MESSAGES/demo.mo
    assert (not (has-catalogs $tmp))
    mkdir ($catalog | path dirname)
    touch $catalog
    assert (not (has-catalogs $tmp))
    "catalog" | save -f $catalog
    assert (has-catalogs $tmp)

    # The one eligible literal, lookalikes, and the same bytes in writable
    # storage all occur in one ELF. Link a second copy without gettext.
    let base = "/nix/store/0123456789abcdef0123456789abcdef-test"
    let source = '
        #include <libintl.h>
        const char good[] = "\0@BASE@/share/locale";
        const char longer[] = "\0@BASE@/share/locales";
        const char prefix[] = "field=@BASE@/share/locale";
        char writable[] = "\0@BASE@/share/locale";
        int main(void) {
        #ifdef USE_GETTEXT
            return !bindtextdomain("demo", good + 1);
        #else
            return 0;
        #endif
        }
    ' | str replace -a '@BASE@' $base
    let file = $tmp | path join "test with spaces"
    $source | ^cc -O1 -x c - -o $file
    let unlinked = open --raw $file
    relocate-catalogs $file $base
    assert equal (open --raw $file) $unlinked
    $source | ^cc -O1 -DUSE_GETTEXT -x c - -o $file
    let before = open --raw $file
    relocate-catalogs $file $"($base)-other"
    assert equal (open --raw $file) $before
    relocate-catalogs $file $base
    let after = open --raw $file
    assert equal ($after | bytes length) ($before | bytes length)
    let old = $"($base)/share/locale" | into binary
    assert equal ($before | bytes index-of -a $old | length) 4
    assert equal ($after | bytes index-of -a $old | length) 3
    assert (($after | bytes index-of ($"field=($base)/share/locale" | into binary)) >= 0)
    assert (($after | bytes index-of ($"($base)/share/locales" | into binary)) >= 0)
    assert (^readelf -p .data $file | str contains $"($base)/share/locale")
    assert (^readelf -p .rodata $file | str contains "/usr/share/locale")
    relocate-catalogs $file $base
    assert equal (open --raw $file) $after
}
