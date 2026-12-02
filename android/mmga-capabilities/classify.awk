BEGIN { FS = "\t" }

phase == "profiles" {
    if ($0 !~ /^#/ && NF == 11) {
        profiles[++count] = $1
        for (i = 2; i <= NF; i++)
            expected[count, i] = $i
        if (++seen[$1] > 1)
            invalid = 1
    } else if ($0 !~ /^#/) {
        invalid = 1
    }
    next
}

phase == "drivers" {
    if ($0 == "# mmga-driver-catalog-v1")
        catalog_headers++
    if ($0 !~ /^#/) {
        if (NF != 14 || $1 !~ /^0x[0-9A-F][0-9A-F][0-9A-F][0-9A-F]$/ ||
            $2 !~ /^[0-9]+$/ || $3 !~ /^(csf|jm)$/ || $4 !~ /^[0-9]+\.[0-9]+$/ ||
            $5 !~ /^(4096|16384|65536)$/ || $6 != "aarch64" || $7 != "ubuntu-26.04" ||
            $8 != "glibc-2.43" || length($9) != 40 || $9 ~ /[^0-9a-f]/ ||
            $10 !~ /^[A-Za-z0-9.+~:-]+$/ || $11 != "mmga-mesa-wayland_" $10 "_arm64.deb" ||
            length($12) != 64 || $12 ~ /[^0-9a-f]/ || length($13) != 64 || $13 ~ /[^0-9a-f]/ ||
            $14 !~ /^[a-zA-Z0-9._-]+$/) {
            invalid = 1
        } else {
            driver_count++
            for (i = 1; i <= NF; i++)
                drivers[driver_count, i] = $i
        }
    }
    next
}

phase == "report" {
    if (NF != 2 || $1 in observed)
        invalid = 1
    observed[$1] = $2
    print
}

END {
    if (invalid || catalog_headers != 1 || observed["schema"] != "mmga-android-capabilities-v1")
        exit 1
    profile = "unqualified"
    fields = split(observed["mali_gpuinfo"], gpu, / +/)
    if (observed["mali_char_device_count"] == 1) {
        for (i = 1; i <= count; i++) {
            if (gpu[1] == expected[i, 2] && gpu[fields] == expected[i, 3] &&
                observed["architecture"] == expected[i, 4] && observed["model"] == expected[i, 5] &&
                observed["platform"] == expected[i, 6] && observed["kernel_release"] == expected[i, 7] &&
                observed["kbase_module"] == expected[i, 8] && observed["kbase_srcversion"] == expected[i, 9] &&
                observed["kbase_build_note_sha256"] == expected[i, 10] &&
                (observed["kbase_vendor_module_sha256"] ":" observed["kernel_btf_sha256"]) == expected[i, 11]) {
                if (profile != "unqualified")
                    exit 1
                profile = profiles[i]
            }
        }
    }
    printf "adapter_profile\t%s\n", profile
    selection = "catalog-empty"
    if (driver_count && observed["mali_char_device_count"] == 1 && observed["kbase_query"] == "queried") {
        selection = "no-matching-driver"
        for (i = 1; i <= driver_count; i++) {
            if (observed["mali_gpu_product"] == drivers[i, 1] && observed["mali_gpu_arch"] == drivers[i, 2] &&
                observed["kbase_api"] == drivers[i, 3] && observed["kbase_uapi"] == drivers[i, 4] &&
                observed["android_page_size"] == drivers[i, 5] && observed["architecture"] == drivers[i, 6]) {
                selected = i
                matches++
            }
        }
        if (matches == 1) {
            selection = "guest-validation-required"
            printf "driver_candidate_target\t%s/%s\n", drivers[selected, 7], drivers[selected, 8]
            printf "driver_candidate_mesa_commit\t%s\n", drivers[selected, 9]
            printf "driver_candidate_version\t%s\n", drivers[selected, 10]
            printf "driver_candidate_deb\t%s\n", drivers[selected, 11]
            printf "driver_candidate_sha256\t%s\n", drivers[selected, 12]
            printf "driver_candidate_icd_sha256\t%s\n", drivers[selected, 13]
            printf "driver_candidate_evidence\t%s\n", drivers[selected, 14]
        } else if (matches > 1) {
            selection = "ambiguous"
        }
    } else if (driver_count) {
        selection = "host-query-unavailable"
    }
    printf "driver_selection\t%s\n", selection
}
