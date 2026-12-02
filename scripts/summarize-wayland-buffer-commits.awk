# A buffer commit is an outgoing wl_surface.commit after a non-null attach.
# Match surface IDs independently, including auxiliary client surfaces.
/ -> wl_surface[@#][0-9]+[.]attach\(/ {
    match($0, /wl_surface[@#][0-9]+/)
    surface = substr($0, RSTART, RLENGTH)
    pending[surface] = $0 ~ /[.]attach\(wl_buffer[@#][0-9]+,/
}
/ -> wl_surface[@#][0-9]+[.]commit\(/ {
    match($0, /wl_surface[@#][0-9]+/)
    surface = substr($0, RSTART, RLENGTH)
    if (!pending[surface]) next
    delete pending[surface]

    if ($0 ~ /^\[[0-9][0-9]:[0-9][0-9]:[0-9][0-9][.][0-9]+\]/) {
        time = 3600 * substr($0, 2, 2) + 60 * substr($0, 5, 2) + substr($0, 8, 9)
        period = 86400
    } else if ($0 ~ /^\[[[:blank:]]*[0-9]+[.][0-9]+\]/) {
        # libwayland 1.24 prints milliseconds from an unsigned 32-bit microsecond clock.
        time = substr($0, 2) / 1000
        period = 4294.967296
    } else {
        next
    }
    if (count && time + offset < last - period / 2) offset += period
    time += offset
    if (count == 0) first = time
    if (count && time - last > gap) gap = time - last
    if (time > last || count == 0) last = time
    count++
}
END {
    printf "commits=%d\nactive_span_s=%.3f\nmax_gap_s=%.3f\n", count, last - first, gap
    if (clock && count) printf "clock_period_s=%.6f\nfirst_commit_clock_s=%.6f\nlast_commit_clock_s=%.6f\n", period, first, last
    if (duration > 0 && (count < duration || last - first < duration - 5 || gap > 5)) exit 1
}
