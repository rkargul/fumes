#!/bin/bash
# Builds Fumes.app into build/.
#
# Ad hoc signs by default so notifications and launch-at-login can register.
# For a distributable build, set DEVELOPER_ID to your Developer ID Application
# identity. Signing is never faked: if an identity is given it must be real.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED="$ROOT/build/DerivedData"
OUTPUT="$ROOT/build"

cd "$ROOT"
rm -rf "$OUTPUT/Fumes.app"
mkdir -p "$OUTPUT"

# Signing identity matters more than it looks. macOS binds Keychain "Always
# Allow" decisions to the app's code signing identity, and an ad hoc signature
# has no stable one: its hash changes on every build, so every rebuild is a new
# app to macOS and the user is asked for their password again.
#
# Preference order: an explicit DEVELOPER_ID, else any stable local identity,
# else ad hoc with a warning.
if [[ -n "${DEVELOPER_ID:-}" ]]; then
    IDENTITY="$DEVELOPER_ID"
    echo "==> Signing with: $IDENTITY"
else
    MATCHES=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep -oE '"(Developer ID Application|Apple Development)[^"]*"' \
        | tr -d '"' || true)
    IDENTITY=$(printf '%s\n' "$MATCHES" | head -1)

    if [[ -n "$IDENTITY" ]]; then
        echo "==> Signing with local identity: $IDENTITY"
        echo "    Stable across rebuilds, so Keychain access only has to be granted once."
        if [[ $(printf '%s\n' "$MATCHES" | wc -l) -gt 1 ]]; then
            echo "    Multiple identities matched; using the first. Candidates:"
            printf '%s\n' "$MATCHES" | sed 's/^/      /'
            echo "    Set DEVELOPER_ID to select a different one."
        fi
    else
        IDENTITY="-"
        echo "==> Ad hoc signing: no signing identity found."
        echo "    WARNING: the identity changes on every build, so macOS will ask for"
        echo "    Keychain permission again after each rebuild. Set DEVELOPER_ID, or add"
        echo "    a free Apple Development certificate in Xcode > Settings > Accounts."
    fi
fi
SIGN_ARGS=(CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual)
# `xcodebuild build` otherwise signs with get-task-allow, which lets other programs
# attach to the app and read its memory. This also strips local paths.
if [[ "$CONFIGURATION" == "Release" ]]; then
    SIGN_ARGS+=(DEPLOYMENT_POSTPROCESSING=YES)
fi

echo "==> Building $CONFIGURATION"
xcodebuild \
    -project Fumes.xcodeproj \
    -scheme Fumes \
    -configuration "$CONFIGURATION" \
    -destination 'platform=macOS' \
    -derivedDataPath "$DERIVED" \
    "${SIGN_ARGS[@]}" \
    build

cp -R "$DERIVED/Build/Products/$CONFIGURATION/Fumes.app" "$OUTPUT/"

echo "==> Verifying signature"
codesign --verify --strict --verbose=2 "$OUTPUT/Fumes.app"
codesign -dv "$OUTPUT/Fumes.app" 2>&1 | grep -E '^(Identifier|Signature|Authority|TeamIdentifier)' || true

echo "==> Built $OUTPUT/Fumes.app"
du -sh "$OUTPUT/Fumes.app"
