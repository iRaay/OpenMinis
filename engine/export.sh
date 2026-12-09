#!/usr/bin/env bash
# ============================================================================
# Minis iOS Engine — IPA export
#
# Packs the archived Minis.app into build/export/Minis.ipa and validates the
# result. Signing is not applied: the archive is built unsigned and the IPA is
# intended for sideloading tools, so no ExportOptions provisioning is needed.
#
# Usage: engine/export.sh
# ============================================================================
set -Eeuo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config.sh"

log_step "📤 Minis iOS Engine — Export IPA"

if [ ! -d "$ARCHIVE_PATH" ]; then
    log_fail "Archive not found: $ARCHIVE_PATH (run engine/build.sh first)"
    exit 1
fi

APP_PATH="$(find "$ARCHIVE_PATH/Products/Applications" -maxdepth 1 -type d -name "$APP_NAME.app" -print -quit)"
if [ -z "$APP_PATH" ]; then
    log_fail "No $APP_NAME.app found in the archive."
    echo "Contents:"
    find "$ARCHIVE_PATH/Products" -maxdepth 2 -print 2>/dev/null || true
    exit 1
fi
log_ok "Application: $(basename "$APP_PATH")"

# Fail loudly on a bundle that cannot contain a runnable app.
if [ ! -d "$APP_PATH" ] || [ ! -e "$APP_PATH/Info.plist" ]; then
    log_fail "Application bundle is incomplete: $APP_PATH"
    exit 1
fi

rm -rf "$STAGING_DIR" "$EXPORT_DIR"
mkdir -p "$STAGING_DIR/Payload" "$EXPORT_DIR"
cp -R "$APP_PATH" "$STAGING_DIR/Payload/"

IPA_PATH="$EXPORT_DIR/$APP_NAME.ipa"
(
    cd "$STAGING_DIR"
    /usr/bin/zip -qry "$REPO_ROOT/$IPA_PATH" Payload
)
rm -rf "$STAGING_DIR"

if [ ! -s "$IPA_PATH" ]; then
    log_fail "IPA was not created or is empty: $IPA_PATH"
    exit 1
fi

if ! /usr/bin/unzip -tq "$IPA_PATH" >/dev/null; then
    log_fail "IPA archive is corrupt: $IPA_PATH"
    exit 1
fi

if ! /usr/bin/unzip -l "$IPA_PATH" | grep -q "Payload/$APP_NAME\.app/"; then
    log_fail "IPA does not contain Payload/$APP_NAME.app/"
    exit 1
fi

# Record the artifact for the workflow output step.
cat >> "$CONFIG_FILE" <<EOF
IPA_PATH="$IPA_PATH"
IPA_NAME="$APP_NAME.ipa"
EXPORTED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
EOF

log_step "✅ IPA Ready"
echo "IPA: $IPA_PATH"
echo "Size:"
du -h "$IPA_PATH" | sed 's/^/   /'
