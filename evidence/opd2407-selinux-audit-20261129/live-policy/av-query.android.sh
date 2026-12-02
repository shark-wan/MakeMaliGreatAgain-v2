#!/system/bin/sh
set -eu
policy=/sys/fs/selinux
class_index() { tr -d '\000' <"$policy/class/$1/index"; }
query() {
    source=$1 target=$2 class=$3 permission=$4
    class_number=$(class_index "$class")
    perm_number=$(tr -d '\000' <"$policy/class/$class/perms/$permission")
    answer=$(
        exec 7<>"$policy/access"
        printf '%s %s %s' "$source" "$target" "$class_number" >&7
        tr -d '\000' <&7
    )
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$source" "$target" "$class" "$permission" "$perm_number" "$answer"
}
security=$(tr -d '\000' <"$policy/initial_contexts/security")
root_domain=$(tr -d '\000\n' </proc/self/attr/current)
test "$root_domain" = u:r:ksu:s0
printf 'source\ttarget\tclass\tpermission\tpermission_index\tallowed_decided_auditallow_auditdeny_seq_flags\n'
query "$root_domain" "$security" security setenforce
query "$root_domain" "$security" security read_policy
query "$root_domain" u:object_r:selinuxfs:s0 file write
query "$root_domain" u:object_r:shell_exec:s0 file execute_no_trans
query "$root_domain" u:object_r:toolbox_exec:s0 file execute_no_trans
query u:r:droidspacesd:s0 u:object_r:droidspacesd_exec:s0 file execute_no_trans
query u:r:surfaceflinger:s0 u:r:droidspacesd:s0 fd use
query u:r:surfaceflinger:s0 "$root_domain" fd use
for pid in $(pidof com.anland.consumer.mali); do
    app=$(tr -d '\000\n' <"/proc/$pid/attr/current")
    query "$app" u:r:droidspacesd:s0 fd use
    query "$app" "$root_domain" fd use
done
