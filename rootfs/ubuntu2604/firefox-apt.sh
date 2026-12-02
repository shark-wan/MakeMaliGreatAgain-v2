#!/usr/bin/env bash

# Install the Mozilla trust root before the guest updates its APT indexes.
stage_firefox_apt() {
    local root=$1 keyring
    local fingerprint=35BAA0B33E9EB396F59CA838C0BA5CE6DC6315A3
    local base_url=https://packages.mozilla.org/apt
    keyring=$root/usr/share/keyrings/packages.mozilla.org.asc

    install -d -m 0755 -- "${keyring%/*}" "$root/etc/apt/sources.list.d" \
        "$root/etc/apt/preferences.d"
    curl --fail --silent --show-error --location --retry 2 \
        --output "$keyring" "$base_url/repo-signing-key.gpg" || return 1
    if ! gpg --batch --show-keys --with-colons -- "$keyring" | awk -F: -v expected="$fingerprint" '
        $1 == "pub" { keys++; primary = 1 }
        $1 == "fpr" && primary { matches += ($10 == expected); primary = 0 }
        END { exit !(keys == 1 && matches == 1) }
    '; then
        printf 'The Mozilla APT signing key fingerprint did not match.\n' >&2
        return 1
    fi
    chmod 0644 "$keyring"
    cat >"$root/etc/apt/sources.list.d/mozilla.sources" <<SOURCE
Types: deb
URIs: $base_url
Suites: mozilla
Components: main
Architectures: arm64
Signed-By: /usr/share/keyrings/packages.mozilla.org.asc
SOURCE

    cat >"$root/etc/apt/preferences.d/mmga-mozilla" <<'PREFERENCES'
Package: firefox firefox-l10n-zh-cn
Pin: origin packages.mozilla.org
Pin-Priority: 1000
PREFERENCES
}
