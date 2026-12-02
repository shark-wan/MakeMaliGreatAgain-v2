#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
cc -O2 -Wall -Wextra -Werror -o build/kwin-card0-probe \
  tests/kwin-card0-probe.c $(pkg-config --cflags --libs egl gbm libdrm)
