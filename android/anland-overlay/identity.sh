#!/system/bin/sh

anland=com.anland.consumer
manager=com.sukisu.nova
busybox=/data/adb/ksu/bin/busybox
ksud=/data/adb/ksud
apk_sha=b28078d39d93e7a24104c7cba2e97b2bfc0936ace622f44bb782f7b1eb525720
stock_lib_sha=0cba99e4cc8475f310abdaf6b9353f360fe80fa585b3d186e2bfe81c5c11a1fa

hash_is() {
    local digest
    digest=$(sha256sum "$1") || return 1
    test "${digest%% *}" = "$2"
}
