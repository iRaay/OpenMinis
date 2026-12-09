#!/usr/bin/env bash
# ============================================================================
# Minis iOS Engine — native dependencies
#
# Builds the vendored native libraries that Minis.xcodeproj links against, in
# the order the project requires:
#
#   1. deps/build_lame.sh             → LAME static library (MP3 encoding)
#   2. deps/build_ffmpeg.sh           → FFmpeg .xcframeworks (links LAME)
#   3. deps/build_ish.sh              → libish/libish_emu/libfakefs + VDSO
#   4. deps/prepare_alpine_rootfs.sh  → alpine-rootfs.zip (guest filesystem)
#   5. deps/build_rclone_ios.sh       → Rclone.xcframework (needs Go)
#
# Order matters: FFmpeg links LAME, and iSH's libraries must exist before the
# rootfs packager runs. Skipping any step produces link errors at Xcode time.
#
# Usage: engine/native-deps.sh [--clean] [--only lame|ffmpeg|ish|rootfs|rclone]
# ============================================================================
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

# Argument parsing. Accepted forms:
#   native-deps.sh
#   native-deps.sh --clean
#   native-deps.sh --only ffmpeg
#   native-deps.sh --clean --only rootfs
# Flags are accepted in any order so callers do not have to remember a layout.
CLEAN_DEPS="false"
ONLY_DEP=""
for arg in "$@"; do
    case "$arg" in
        --clean) CLEAN_DEPS="true" ;;
        --only)  ;;
        lame|ffmpeg|ish|rootfs|rclone)
            case "$arg" in
                lame)   ONLY_DEP="build_lame.sh" ;;
                ffmpeg) ONLY_DEP="build_ffmpeg.sh" ;;
                ish)    ONLY_DEP="build_ish.sh" ;;
                rootfs) ONLY_DEP="prepare_alpine_rootfs.sh" ;;
                rclone) ONLY_DEP="build_rclone_ios.sh" ;;
            esac
            ;;
        *)
            echo "❌ Unknown argument: $arg" >&2
            echo "   Usage: native-deps.sh [--clean] [--only lame|ffmpeg|ish|rootfs|rclone]" >&2
            exit 1
            ;;
    esac
done

log_step "🧩 Minis iOS Engine — Native Dependencies"

# ----------------------------------------------------------------------------
# Fast path: dependency artifacts already present
# ----------------------------------------------------------------------------
# In CI the artifacts are restored from cache, so rebuilding them would burn
# ~9 minutes for nothing. Only an explicit --clean or --only forces a rebuild.
if [ "$ONLY_DEP" != "" ]; then
    log_warn "Rebuilding a single dependency: $ONLY_DEP"
elif [ "$SKIP_NATIVE_DEPS" = "true" ] && [ "$CLEAN_DEPS" != "true" ]; then
    if dependencies_present; then
        log_ok "SKIP_NATIVE_DEPS=true and artifacts present — skipping native build"
        exit 0
    fi
    log_warn "SKIP_NATIVE_DEPS=true but artifacts are incomplete; building anyway"
elif [ "$CLEAN_DEPS" != "true" ] && dependencies_present; then
    log_ok "Dependency artifacts already present — nothing to rebuild"
    echo "   (pass --clean to force a rebuild)"
    exit 0
fi

# ----------------------------------------------------------------------------
# 1. Submodules (deps/ish provides the iSH kernel sources)
# ----------------------------------------------------------------------------
log_step "📦 Step 1/6 — Submodules"

if [ ! -f .gitmodules ]; then
    log_fail ".gitmodules is missing; cannot fetch deps/ish."
    exit 1
fi

# Only deps/ish is required for an iOS build. deps/proot backs the Android
# sandbox and is intentionally skipped here — it is large and unused on macOS.
log_ok "Required for iOS: $ISH_SUBMODULE (deps/proot skipped — Android only)"

export GIT_TERMINAL_PROMPT=0
export GIT_ASKPASS=/usr/bin/false

git -c protocol.file.allow=never -c credential.helper= submodule sync -- "$ISH_SUBMODULE" || true
git -c protocol.file.allow=never -c credential.helper= \
    submodule update --init --depth 1 -- "$ISH_SUBMODULE"

if [ ! -d "$ISH_SUBMODULE/fs" ]; then
    log_fail "deps/ish did not populate correctly (missing $ISH_SUBMODULE/fs)."
    exit 1
fi
log_ok "deps/ish populated"

# ----------------------------------------------------------------------------
# 2. Host tools
# ----------------------------------------------------------------------------
log_step "🛠 Step 2/6 — Host Toolchain"

if command -v brew >/dev/null 2>&1; then
    brew install ninja llvm lld libarchive pkg-config meson || true
else
    log_warn "Homebrew not found; assuming tools are preinstalled."
fi

# ----------------------------------------------------------------------------
# 3. Go toolchain, pinned to the version in go.mod
# ----------------------------------------------------------------------------
log_step "🐹 Step 3/6 — Go Toolchain"

REQUIRED_GO="$(required_go_version)"
echo "   required by go.mod: $REQUIRED_GO"

go_is_compatible() {
    command -v go >/dev/null 2>&1 || return 1
    local installed
    installed=$(go version 2>/dev/null | awk '{print $3}' | sed 's/^go//')
    [ -n "$installed" ] || return 1
    # Any installed Go is acceptable as a bootstrap: GOTOOLCHAIN makes the
    # pinned version download itself. We only need *a* working go binary.
    echo "   bootstrap Go: $installed"
    return 0
}

if go_is_compatible; then
    log_ok "Go available for bootstrap"
else
    log_step "Installing Go..."
    if command -v brew >/dev/null 2>&1; then
        brew install go || true
    fi
    if [ -x /opt/homebrew/bin/go ]; then export PATH="/opt/homebrew/bin:$PATH"; fi
    if [ -x /usr/local/bin/go ];  then export PATH="/usr/local/bin:$PATH"; fi

    if ! command -v go >/dev/null 2>&1; then
        GO_ARCH="$(uname -m)"
        GO_TARBALL="go${REQUIRED_GO}.darwin-${GO_ARCH}.tar.gz"
        log_warn "Installing official tarball: $GO_TARBALL"
        curl -fsSL "https://go.dev/dl/$GO_TARBALL" -o "/tmp/$GO_TARBALL"
        rm -rf /usr/local/go
        tar -C /usr/local -xzf "/tmp/$GO_TARBALL"
        export PATH="/usr/local/go/bin:$PATH"
    fi

    command -v go >/dev/null 2>&1 || { log_fail "Go toolchain unavailable."; exit 1; }
    log_ok "Go installed: $(go version)"
fi

# Pin the exact toolchain declared by the module so newer Go releases cannot
# break the pinned dependency graph.
export GOTOOLCHAIN="go${REQUIRED_GO}"
log_ok "Pinned GOTOOLCHAIN=go${REQUIRED_GO} (from $RCLONE_GOMOD)"

# ----------------------------------------------------------------------------
# 4. LLVM paths for the guest builds
# ----------------------------------------------------------------------------
export PATH="/opt/homebrew/opt/llvm/bin:/opt/homebrew/opt/lld/bin:$PATH"
export LDFLAGS="-L/opt/homebrew/opt/llvm/lib -L/opt/homebrew/opt/lld/lib ${LDFLAGS:-}"
export CPPFLAGS="-I/opt/homebrew/opt/llvm/include ${CPPFLAGS:-}"
log_ok "LLVM paths exported"

# ----------------------------------------------------------------------------
# 5. Build order
# ----------------------------------------------------------------------------
log_step "🔨 Step 5/6 — Dependency Build Order"

for script in build_lame.sh build_ffmpeg.sh build_ish.sh prepare_alpine_rootfs.sh; do
    if [ ! -f "deps/$script" ]; then
        log_fail "Missing deps/$script"
        exit 1
    fi
    chmod +x "deps/$script"
done

if [ "$CLEAN_DEPS" = "true" ]; then
    log_warn "Cleaning previous dependency artifacts..."
    rm -rf deps/libs deps/include deps/frameworks deps/resources deps/lame-build deps/build
fi

run_dep() {
    echo ""
    echo "---------- $1 ----------"
    "./deps/$1"
}

# --only lets a caller rebuild a single dependency without redoing the whole
# chain. Dependencies outside the requested set are skipped, which is useful
# when one library changed or failed on its own.
should_build() {
    [ -z "$ONLY_DEP" ] && return 0
    [ "$ONLY_DEP" = "$1" ]
}

build_dep() {
    local name="$1"
    if should_build "$name"; then
        run_dep "$name"
    else
        echo ""
        echo "---------- $name (skipped: ONLY_DEP=$ONLY_DEP) ----------"
    fi
}

build_dep build_lame.sh
build_dep build_ffmpeg.sh
build_dep build_ish.sh
build_dep prepare_alpine_rootfs.sh

if [ -f deps/build_rclone_ios.sh ]; then
    chmod +x deps/build_rclone_ios.sh
    build_dep build_rclone_ios.sh
else
    log_warn "deps/build_rclone_ios.sh not found — skipping Rclone."
fi

# ----------------------------------------------------------------------------
# 6. Verify what Xcode will link
# ----------------------------------------------------------------------------
if [ "$ONLY_DEP" != "" ]; then
    log_step "✅ Single Dependency Complete ($ONLY_DEP)"
    exit 0
fi

log_step "🔎 Step 6/6 — Verifying Artifacts"

verify_paths() {
    local description="$1"
    shift
    local missing="false"
    local candidate
    for candidate in "$@"; do
        if [ ! -e "$candidate" ]; then
            log_fail "$description missing: $candidate"
            missing="true"
        fi
    done
    [ "$missing" = "false" ] && log_ok "$description"
    return 0
}

# Match any FFmpeg framework rather than enumerating each one, since the set
# depends on the configure flags in build_ffmpeg.sh.
if compgen -G "$DEPS_FRAMEWORKS/FFmpeg.xcframework" >/dev/null 2>&1; then
    log_ok "FFmpeg framework present"
else
    log_fail "FFmpeg framework missing in $DEPS_FRAMEWORKS"
fi

verify_paths "iSH static libraries" "$DEPS_LIBS"
verify_paths "iSH headers" "$DEPS_INCLUDE"
verify_paths "Alpine rootfs" "$DEPS_RESOURCES/alpine-rootfs.zip"
verify_paths "RootfsPatch bundle" "$DEPS_RESOURCES/RootfsPatch.bundle"
verify_paths "Rclone XCFramework" "$DEPS_FRAMEWORKS/Rclone.xcframework"

log_step "✅ Native Dependencies Complete"
