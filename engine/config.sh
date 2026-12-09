#!/usr/bin/env bash
# ============================================================================
# Minis iOS Engine — shared configuration
#
# This engine is deliberately specific to THIS repository. It is not a generic
# iOS builder: the project path, scheme, dependency order, and toolchain
# versions are fixed here because they are properties of the Minis app and its
# vendored native dependencies.
#
# Sourced by every other script in engine/ — do not run it directly.
#
# Compatibility target: macOS system bash 3.2 (no associative arrays, no
# mapfile, no empty-array expansion under `set -u`).
# ============================================================================

# Resolve the repository root from this file's location so the engine works
# from any working directory inside the repository.
ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$ENGINE_DIR/.." && pwd)"
cd "$REPO_ROOT"

# ----------------------------------------------------------------------------
# Fixed identity of this repository's iOS app
# ----------------------------------------------------------------------------
XCODEPROJ="src/ios/Minis.xcodeproj"
SCHEME="Minis"
APP_NAME="Minis"

# ----------------------------------------------------------------------------
# Build directories (all under build/, which is gitignored)
# ----------------------------------------------------------------------------
BUILD_DIR="build"
LOG_DIR="build/logs"
ARCHIVE_PATH="build/Minis.xcarchive"
DERIVED_DATA_PATH="build/DerivedData"
EXPORT_DIR="build/export"
STAGING_DIR="build/ipa-staging"
CONFIG_FILE="build/engine.env"

# ----------------------------------------------------------------------------
# Native dependency paths — referenced by Minis.xcodeproj relative to src/ios
# ----------------------------------------------------------------------------
DEPS_LIBS="deps/libs"
DEPS_INCLUDE="deps/include"
DEPS_FRAMEWORKS="deps/frameworks"
DEPS_RESOURCES="deps/resources"
ISH_SUBMODULE="deps/ish"
RCLONE_GOMOD="deps/rclone-mobile/go.mod"

# ----------------------------------------------------------------------------
# Toolchain requirements
# ----------------------------------------------------------------------------
# deps/rclone-mobile pins a Go version; newer toolchains break the pinned
# go-json-experiment/json dependency (undefined: json.SkipFunc), so the
# version is read from go.mod rather than assumed.
REQUIRED_GO_FALLBACK="1.25.5"

# ----------------------------------------------------------------------------
# Runtime options (environment overridable; defaults suit a clean CI run)
# ----------------------------------------------------------------------------
CONFIGURATION="${CONFIGURATION:-Release}"
CLEAN_BUILD="${CLEAN_BUILD:-false}"
ALLOW_PACKAGE_PLUGINS="${ALLOW_PACKAGE_PLUGINS:-false}"
# Native dependency builds are the slow part of a cold run; set
# SKIP_NATIVE_DEPS=true when build/ artifacts are restored from cache.
SKIP_NATIVE_DEPS="${SKIP_NATIVE_DEPS:-false}"

case "$CONFIGURATION" in
    Release|Debug) ;;
    *) echo "❌ CONFIGURATION must be Release or Debug (got: $CONFIGURATION)" >&2; exit 1 ;;
esac

case "$ALLOW_PACKAGE_PLUGINS" in
    true|false) ;;
    *) echo "❌ ALLOW_PACKAGE_PLUGINS must be true or false" >&2; exit 1 ;;
esac

# ----------------------------------------------------------------------------
# Logging helpers
# ----------------------------------------------------------------------------
log_step() {
    echo ""
    echo "======================================"
    echo "$1"
    echo "======================================"
}

log_ok()   { echo "✅ $1"; }
log_warn() { echo "⚠️ $1"; }
log_fail() { echo "❌ $1" >&2; }

# ----------------------------------------------------------------------------
# Go version parsing
# ----------------------------------------------------------------------------
required_go_version() {
    if [ -f "$RCLONE_GOMOD" ]; then
        local v
        v=$(awk '/^go [0-9]/ {print $2; exit}' "$RCLONE_GOMOD")
        if [ -n "$v" ]; then
            echo "$v"
            return 0
        fi
    fi
    echo "$REQUIRED_GO_FALLBACK"
}


# ----------------------------------------------------------------------------
# Speed profile
#
# A cold run has to build every native dependency and compile the whole app.
# Two switches keep repeat runs cheap without changing what is produced:
#
#   SKIP_NATIVE_DEPS=true   dependency artifacts are already present (restored
#                           from cache); skip the multi-minute native build.
#   FAST_BUILD=true         trade debuggability for speed: no index store, no
#                           dSYM generation. The IPA is byte-comparable in
#                           behaviour; only symbolication artefacts differ.
# ----------------------------------------------------------------------------
FAST_BUILD="${FAST_BUILD:-false}"

case "$FAST_BUILD" in
    true|false) ;;
    *) echo "❌ FAST_BUILD must be true or false" >&2; exit 1 ;;
esac

# Whether the dependency artifacts Xcode links already exist. Used to decide
# whether a native build is required at all.
dependencies_present() {
    [ -d "$DEPS_LIBS" ] || return 1
    [ -d "$DEPS_INCLUDE" ] || return 1
    [ -e "$DEPS_RESOURCES/alpine-rootfs.zip" ] || return 1
    [ -e "$DEPS_FRAMEWORKS/Rclone.xcframework" ] || return 1
    # FFmpeg framework presence depends on the configure flags in
    # build_ffmpeg.sh, so any FFmpeg bundle counts.
    ls "$DEPS_FRAMEWORKS"/FFmpeg*.xcframework >/dev/null 2>&1 || return 1
    return 0
}
