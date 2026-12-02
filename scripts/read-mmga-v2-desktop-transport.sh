#!/usr/bin/env bash
# Run in the guest as root and print the active KWin transport and PID.
set -euo pipefail

main=$(systemctl show -p MainPID --value mmga-droidspaces-desktop.service)
[[ $main =~ ^[1-9][0-9]*$ && $main != 1 ]]
group=$(sed -n 's/^0:://p' "/proc/$main/cgroup")
[[ $group == /* && $group != / ]]
uid=$(id -u MMGA)
kwin=
for name in /proc/[0-9]*/comm; do
    if ! read -r name_value 2>/dev/null <"$name" || [[ $name_value != kwin_wayland ]]; then continue; fi
    process=${name%/comm}
    scope=$(sed -n 's/^0:://p' "$process/cgroup" 2>/dev/null) || continue
    [[ $scope == "$group" || $scope == "$group/"* ]] || continue
    owner=$(awk '$1 == "Uid:" { print $2 }' "$process/status" 2>/dev/null) || continue
    [[ $owner == "$uid" && $(readlink "$process/exe") == /usr/bin/kwin_wayland ]] || continue
    [[ -z $kwin ]] || { printf 'More than one active desktop KWin process.\n' >&2; exit 1; }
    kwin=$process
done
[[ -n $kwin ]] || { printf 'The active desktop KWin process was not found.\n' >&2; exit 1; }

environment=$(tr '\000' '\n' <"$kwin/environ")
value=$(sed -n 's/^PANVK_KBASE_DRI3=//p' <<<"$environment")
case $value in
    0) transport=shm ;;
    1) transport=dmabuf ;;
    '')
        if grep -q '^PANVK_KBASE_DRI3=' <<<"$environment"; then
            printf 'KWin has an empty PANVK_KBASE_DRI3 value.\n' >&2
            exit 1
        fi
        transport=default
        ;;
    *) printf 'Unsupported KWin PANVK_KBASE_DRI3 value.\n' >&2; exit 1 ;;
esac
printf '%s %s\n' "$transport" "${kwin##*/}"
