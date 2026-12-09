#!/usr/bin/env bash
# ============================================================================
# Minis iOS Engine — project verification
#
# Confirms the fixed facts this engine depends on before spending time on a
# long native build: the project file exists, the Minis scheme is shared, the
# scheme builds an application (not a test bundle or extension), and the
# native dependency artifacts Xcode links are either present or about to be
# built.
#
# Usage: engine/verify.sh
# ============================================================================
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

log_step "🔎 Minis iOS Engine — Project Verification"

# ----------------------------------------------------------------------------
# Project and scheme
# ----------------------------------------------------------------------------
if [ ! -d "$XCODEPROJ" ]; then
    log_fail "Xcode project not found: $XCODEPROJ"
    exit 1
fi
log_ok "Project: $XCODEPROJ"

SCHEME_FILE="$XCODEPROJ/xcshareddata/xcschemes/$SCHEME.xcscheme"
if [ ! -f "$SCHEME_FILE" ]; then
    log_fail "Shared scheme not found: $SCHEME_FILE"
    echo ""
    echo "The engine builds the shared '$SCHEME' scheme only. Create or commit it with:"
    echo "  xcodebuild -project $XCODEPROJ -list"
    exit 1
fi
log_ok "Shared scheme: $SCHEME"

if ! grep -q "BlueprintName = \"$SCHEME\"" "$SCHEME_FILE"; then
    log_fail "Scheme '$SCHEME' does not build a target named $SCHEME."
    exit 1
fi
log_ok "Scheme builds target: $SCHEME"

if ! grep -q "BuildableName = \"$APP_NAME.app\"" "$SCHEME_FILE"; then
    log_warn "Scheme does not reference $APP_NAME.app explicitly; continuing."
fi

# ----------------------------------------------------------------------------
# Build-time customization
# ----------------------------------------------------------------------------
XCCONFIG="src/ios/Configs/ProviderCustomization.xcconfig"
if [ ! -f "$XCCONFIG" ] && [ -f "$XCCONFIG.example" ]; then
    cp "$XCCONFIG.example" "$XCCONFIG"
    log_ok "Created $XCCONFIG from its example template"
elif [ -f "$XCCONFIG" ]; then
    log_ok "Build-time customization present"
else
    log_warn "No ProviderCustomization.xcconfig; the app compiles but related features fail at runtime."
fi

# ----------------------------------------------------------------------------
# Native dependency readiness (informational; native-deps.sh builds them)
# ----------------------------------------------------------------------------
log_step "📚 Native Dependency Status"

report_dependency() {
    local label="$1"
    shift
    local present="false"
    local candidate
    for candidate in "$@"; do
        [ -e "$candidate" ] && present="true" && break
    done
    if [ "$present" = "true" ]; then
        log_ok "$label"
    else
        log_warn "$label — will be built by engine/native-deps.sh"
    fi
}

report_dependency "iSH libraries" "$DEPS_LIBS"
report_dependency "FFmpeg frameworks" "$DEPS_FRAMEWORKS"
report_dependency "Alpine rootfs" "$DEPS_RESOURCES/alpine-rootfs.zip"
report_dependency "Rclone XCFramework" "$DEPS_FRAMEWORKS/Rclone.xcframework"

# ----------------------------------------------------------------------------
# Toolchain
# ----------------------------------------------------------------------------
log_step "🧰 Toolchain"
if command -v xcodebuild >/dev/null 2>&1; then
    xcodebuild -version | sed 's/^/   /'
    swift --version 2>/dev/null | head -1 | sed 's/^/   /' || true
else
    log_fail "xcodebuild not found — this script must run on macOS with Xcode installed."
    exit 1
fi

DEPLOY_TARGET="$(awk -F'= ' '/IPHONEOS_DEPLOYMENT_TARGET = / {print $2; exit}' "$XCODEPROJ/project.pbxproj" | tr -d ';')"
log_ok "Deployment target: ${DEPLOY_TARGET:-unknown}"

log_step "✅ Verification Complete"
