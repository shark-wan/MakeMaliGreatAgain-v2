#!/usr/bin/env bash
set -euo pipefail

# Adapted from Goldzxcbug's Ubuntu 26.04 KDE profile at
# 7b37ff3ef24b33fce71a55f68b4c2fe94f289b06.
# Copyright (c) 2026 Goldzxcbug. See ../opd2407/kde-full/LICENSE-Goldzxcbug.
# MMGA supplies its own Anland backends, session and Mali libraries.
apt-get install -y --no-install-recommends \
    dbus-x11 dbus-user-session kde-plasma-desktop \
    kubuntu-settings-desktop kubuntu-wallpapers \
    pipewire pipewire-alsa pipewire-pulse wireplumber plasma-pa \
    xdg-desktop-portal xdg-desktop-portal-kde powerdevil kscreen \
    systemsettings kde-config-screenlocker konsole dolphin kate ark kio-extras \
    xdg-user-dirs xdg-utils kimageformat6-plugins polkit-kde-agent-1 \
    libcanberra-pulse gstreamer1.0-plugins-base gstreamer1.0-plugins-good \
    sound-theme-freedesktop locales fonts-noto-cjk fonts-noto-color-emoji \
    language-pack-zh-hans language-pack-kde-zh-hans qt6-translations-l10n \
    fcitx5 fcitx5-chinese-addons fcitx5-config-qt fcitx5-frontend-qt6 \
    fcitx5-frontend-gtk3 fcitx5-frontend-gtk4
