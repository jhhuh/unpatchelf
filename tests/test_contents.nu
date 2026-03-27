use std assert
use ../src/contents.nu *

let fixtures = ($env.FILE_PWD | path join "fixtures")

# parse-contents tests
let contents = (open ($fixtures | path join "contents_sample.txt") | parse-contents)
assert equal ($contents | length) 8
assert equal ($contents | first | get path) "usr/bin/ls"
assert equal ($contents | first | get package) "coreutils"

# lookup-soname tests
assert equal (lookup-soname $contents "libc.so.6" "x86_64-linux-gnu") "libc6"
assert equal (lookup-soname $contents "libgcc_s.so.1" "x86_64-linux-gnu") "libgcc-s1"
assert equal (lookup-soname $contents "libssl.so.3" "x86_64-linux-gnu") "libssl3"
assert equal (lookup-soname $contents "ld-linux-x86-64.so.2" "x86_64-linux-gnu") "libc6"

# parse-packages tests
let packages = (open ($fixtures | path join "packages_sample.txt") | parse-packages)
assert equal ($packages | length) 3
assert equal ($packages | first | get package) "libc6"

# get-package-version tests
let ver = (get-package-version $packages "libc6")
assert ($ver | str starts-with "2.36")
assert equal (get-package-version $packages "libssl3") "3.0.15-1~deb12u1"

print "All contents tests passed!"
