#!/usr/bin/env bash
# SPDX-FileCopyrightText: Copyright (c) 2026 jumpstarter contributors
# SPDX-License-Identifier: Apache-2.0
#
# Seed the writable workspace with the read-only build-time caches and tools
# baked into the OpenShell sandbox image.
#
# OpenShell mounts the workspace at /sandbox (an empty volume/PVC) and only
# permits writes there and in /tmp. Everything the Makefiles expect to find in
# $HOME, $GOPATH, $CARGO_HOME, and $LOCALBIN therefore has to be copied out of
# the image once per workspace. Re-running is cheap: each destination gets a
# marker file.
#
# Usage: jumpstarter-warm [--force]
set -euo pipefail

force=0
if [ "${1:-}" = "--force" ]; then
    force=1
fi

# On Kubernetes the workspace is an empty PVC, so HOME may not exist yet.
if [ ! -w /sandbox ]; then
    echo "jumpstarter-warm: /sandbox is not writable by uid $(id -u); the workspace volume must be owned by the sandbox identity" >&2
    exit 1
fi
mkdir -p "$HOME"

seed() {
    local src=$1 dest=$2 name=$3
    if [ ! -d "$src" ]; then
        echo "jumpstarter-warm: skipping ${name} (not baked into this image)"
        return 0
    fi
    if [ -e "$dest/.jumpstarter-seeded" ] && [ "$force" -ne 1 ]; then
        echo "jumpstarter-warm: ${name} already seeded in ${dest}"
        return 0
    fi
    mkdir -p "$dest"
    echo "jumpstarter-warm: seeding ${name} -> ${dest}"
    cp -a "$src/." "$dest/"
    touch "$dest/.jumpstarter-seeded"
}

# Versioned tool copies, envtest assets, and package-manager caches. They live
# outside the workspace by default: the Kubernetes workspace PVC is 2Gi and a
# full toolchain cache does not fit. LOCALBIN must match the Makefiles'
# $(LOCALBIN), which /etc/profile.d exports.
cache_root=${JUMPSTARTER_CACHE_DIR:-/tmp/jumpstarter}
localbin=${LOCALBIN:-$cache_root/bin}
seed /opt/jumpstarter/tools "$localbin" "controller tools and envtest assets"
chmod +x "$localbin"/controller-gen* "$localbin"/setup-envtest* \
         "$localbin"/kustomize* "$localbin"/kind* "$localbin"/grpcurl* \
         "$localbin"/golangci-lint* 2>/dev/null || true

seed /opt/jumpstarter/warm/go-mod "${GOMODCACHE:-$cache_root/go/pkg/mod}" "Go module cache"
seed /opt/jumpstarter/warm/uv "${UV_CACHE_DIR:-$cache_root/uv}" "uv cache"
seed /opt/jumpstarter/warm/cargo "${CARGO_HOME:-$cache_root/cargo}" "Cargo registry cache"

mkdir -p "$cache_root" "$HOME/.cache" "$HOME/.config" "$HOME/.local/share" "$HOME/.local/state"
echo "jumpstarter-warm: done"
