#!/system/bin/sh

PATH=/system/bin:/system/xbin:/vendor/bin
export PATH
umask 077
module=$1
work=$(mktemp -d "$module/.capabilities.XXXXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
trap 'exit 1' HUP INT TERM
/system/bin/sh "$module/probe.sh" "$module/kbase-query" >"$work/raw" || exit 1
awk -f "$module/classify.awk" phase=profiles "$module/profiles.tsv" \
    phase=drivers "$module/drivers.tsv" phase=report "$work/raw" >"$work/report" || exit 1
mv -f -- "$work/report" "$module/capabilities.tsv"
