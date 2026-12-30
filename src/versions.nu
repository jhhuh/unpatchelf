# GLIBC symbol versions have numeric components, including occasional patch levels.
export def version-gt [a: string, b: string]: nothing -> bool {
    let left = $a | split row '.' | each { into int }
    let right = $b | split row '.' | each { into int }
    let count = [($left | length) ($right | length)] | math max
    for i in 0..<$count {
        let x = $left | get -o $i | default 0
        let y = $right | get -o $i | default 0
        if $x != $y { return ($x > $y) }
    }
    false
}

export def max-version [] {
    $in | reduce --fold null {|v, max|
        if $max == null or (version-gt $v $max) { $v } else { $max }
    }
}
