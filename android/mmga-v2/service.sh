#!/system/bin/sh

unset ASH_STANDALONE
export MMGA_KSU_ROOT=${0%/*}
. "$MMGA_KSU_ROOT/lifecycle.sh"
mmga_v2_enabled || exit 0
if conflict=$(mmga_conflicting_module "${MMGA_KSU_ROOT%/*}"); then
    /system/bin/log -t mmga-v2 "Skipping MMGA v2 because $conflict is active."
    exit 1
fi
parts=$MMGA_KSU_ROOT/components
/system/bin/sh "$parts/kbase/service.sh" &
exec /system/bin/sh "$parts/anland/service.sh"
