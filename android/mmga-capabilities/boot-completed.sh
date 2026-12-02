#!/system/bin/sh

unset ASH_STANDALONE
module=${0%/*}
exec /system/bin/sh "$module/record.sh" "$module"
