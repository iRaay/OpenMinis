#!/usr/bin/env bash
# ============================================================================
# Minis iOS Engine — archive build
#
# Archives the fixed Minis scheme for a generic iOS device destination with
# signing disabled, producing build/Minis.xcarchive.
#
# Usage: engine/build.sh
# ============================================================================
set -Eeuo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

mkdir -p "$LOG_DIR" "$EXPORT_DIR"
LOG_FILE="$LOG_DIR/xcodebuild.log"

# ----------------------------------------------------------------------------
# Failure diagnostics
# ----------------------------------------------------------------------------
report_failure() {
    local exit_code=$?
    log_step "❌ Archive Failed"

    echo "Configuration: $CONFIGURATION"
    echo "Scheme: $SCHEME"
    echo "Project: $XCODEPROJ"
    echo "Clean build: $CLEAN_BUILD"
    echo "Plugin validation bypass: $ALLOW_PACKAGE_PLUGINS"

    if [ -f "$LOG_FILE" ]; then
        echo ""
        echo "--------------------------------------"
        echo "🚨 Last matching errors"
        echo "--------------------------------------"
        grep -E "error:|fatal error:|ARCHIVE FAILED|BUILD FAILED|Unable to find a destination|undefined: " \
            "$LOG_FILE" | tail -n 40 || true

        echo ""
        echo "--------------------------------------"
        echo "📋 Last 60 log lines"
        echo "--------------------------------------"
        tail -n 60 "$LOG_FILE"
        echo ""
        echo "Full log: $LOG_FILE"
    fi

    exit "$exit_code"
}
trap report_failure ERR

# ----------------------------------------------------------------------------
# Clean
# ----------------------------------------------------------------------------
if [ "$CLEAN_BUILD" = "true" ]; then
    log_step "🧹 Clean Build"
    rm -rf "$DERIVED_DATA_PATH" "$ARCHIVE_PATH" "$EXPORT_DIR" "$STAGING_DIR" "$LOG_FILE"
    mkdir -p "$LOG_DIR"
    log_ok "Build directories cleaned"
else
    log_warn "Clean build disabled (CLEAN_BUILD=$CLEAN_BUILD)"
fi

# ----------------------------------------------------------------------------
# Package plugin policy
# ----------------------------------------------------------------------------
# The flag is a plain string rather than an array: macOS ships bash 3.2, where
# expanding an empty array as "${arr[@]}" aborts under `set -u`.
PLUGIN_ARGS=""
if [ "$ALLOW_PACKAGE_PLUGINS" = "true" ]; then
    log_warn "ALLOW_PACKAGE_PLUGINS=true → passing -skipPackagePluginValidation"
    PLUGIN_ARGS="-skipPackagePluginValidation"
else
    log_ok "Package plugin validation remains enabled (secure default)"
fi

# Speed switches. Both are build-setting overrides, so the produced application
# is unchanged; only the auxiliary artefacts Xcode would generate are skipped.
SPEED_ARGS=""
if [ "$FAST_BUILD" = "true" ]; then
    log_ok "FAST_BUILD=true → index store and dSYM generation disabled"
    SPEED_ARGS="COMPILER_INDEX_STORE_ENABLE=NO DEBUG_INFORMATION_FORMAT=dwarf"
fi

# ----------------------------------------------------------------------------
# Archive
# ----------------------------------------------------------------------------
log_step "📦 Archiving $APP_NAME"
echo "Project:     $XCODEPROJ"
echo "Scheme:      $SCHEME"
echo "Configuration: $CONFIGURATION"
echo "Destination: generic/platform=iOS"
echo ""

set +e
xcodebuild \
    -project "$XCODEPROJ" \
    -scheme "$SCHEME" \
    -configuration "$CONFIGURATION" \
    -sdk iphoneos \
    -destination "generic/platform=iOS" \
    -derivedDataPath "$DERIVED_DATA_PATH" \
    -archivePath "$ARCHIVE_PATH" \
    $PLUGIN_ARGS \
    $SPEED_ARGS \
    ENABLE_PREVIEWS=NO \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    archive 2>&1 | tee "$LOG_FILE"

XCODE_EXIT="${PIPESTATUS[0]}"
set -e

if [ "$XCODE_EXIT" -ne 0 ]; then
    log_fail "xcodebuild exited with code $XCODE_EXIT"
    exit "$XCODE_EXIT"
fi

if [ ! -d "$ARCHIVE_PATH" ]; then
    log_fail "Archive was not created at $ARCHIVE_PATH"
    exit 1
fi

# Record the outcome for later steps.
cat > "$CONFIG_FILE" <<EOF
ENGINE="$APP_NAME-ios-engine"
ARCHIVE_PATH="$ARCHIVE_PATH"
EXPORT_DIR="$EXPORT_DIR"
SCHEME="$SCHEME"
CONFIGURATION="$CONFIGURATION"
APP_NAME="$APP_NAME"
BUILT_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
EOF

log_step "✅ Archive Complete"
echo "Archive: $ARCHIVE_PATH"
echo "Log:     $LOG_FILE"
