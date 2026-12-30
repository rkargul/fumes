#!/bin/bash
# Produces build/Fumes.zip and build/Fumes.dmg from an existing
# build/Fumes.app. Run scripts/build.sh first.
#
# Notarisation is optional and only attempted when credentials are supplied.
# Nothing here pretends to have notarised a build that was not notarised.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT="$ROOT/build"
APP="$OUTPUT/Fumes.app"

if [[ ! -d "$APP" ]]; then
    echo "error: $APP not found. Run scripts/build.sh first." >&2
    exit 1
fi

cd "$OUTPUT"

NOTARIZE=0
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    NOTARIZE=1
    # Notarisation rejects anything not signed with Developer ID, after a long wait.
    # Not `grep -q`: it stops reading early, which pipefail reports as a failure.
    if ! codesign -dv --verbose=2 Fumes.app 2>&1 | grep '^Authority=Developer ID Application' >/dev/null; then
        echo "error: NOTARY_PROFILE is set but Fumes.app is not signed with a" >&2
        echo "       'Developer ID Application' identity. Rebuild with DEVELOPER_ID set." >&2
        exit 1
    fi

    echo "==> Notarising app with keychain profile: $NOTARY_PROFILE"
    rm -f Fumes-notarize.zip
    ditto -c -k --keepParent Fumes.app Fumes-notarize.zip
    xcrun notarytool submit Fumes-notarize.zip \
        --keychain-profile "$NOTARY_PROFILE" --wait
    rm -f Fumes-notarize.zip
    xcrun stapler staple Fumes.app
fi

# Artifacts are created from the (stapled, if notarised) app.
echo "==> Creating Fumes.zip"
rm -f Fumes.zip
# ditto rather than zip: it preserves the signature and extended attributes.
ditto -c -k --keepParent Fumes.app Fumes.zip

echo "==> Creating Fumes.dmg"
rm -rf dmg-staging Fumes.dmg
mkdir -p dmg-staging
cp -R Fumes.app dmg-staging/
ln -s /Applications dmg-staging/Applications

hdiutil create \
    -volname "Fumes" \
    -srcfolder dmg-staging \
    -ov -format UDZO \
    Fumes.dmg >/dev/null

rm -rf dmg-staging

if [[ $NOTARIZE -eq 1 ]]; then
    echo "==> Notarising dmg"
    xcrun notarytool submit Fumes.dmg \
        --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple Fumes.dmg
    echo "==> Notarised and stapled"
    spctl -a -vv -t exec Fumes.app
else
    echo "==> Skipping notarisation (set NOTARY_PROFILE to enable)."
    echo "    This build is NOT notarised and Gatekeeper will warn on other Macs."
fi

echo
echo "==> Artifacts"
ls -lh Fumes.app Fumes.zip Fumes.dmg 2>/dev/null | awk '{print "   ", $9, $5}'
