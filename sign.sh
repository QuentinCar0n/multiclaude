#!/bin/zsh
# Signs MultiClaude.app with a Developer ID, notarizes it with Apple and staples the ticket.
#   ./sign.sh build/MultiClaude.app
# Needs a "Developer ID Application" identity in a keychain. SIGN_IDENTITY picks one (name or SHA-1);
# without it the first Developer ID Application identity found is used.
# Notarization credentials, one of:
#   NOTARY_PROFILE      a notarytool keychain profile (xcrun notarytool store-credentials <name>)
#   NOTARY_KEY + NOTARY_KEY_ID + NOTARY_ISSUER
#                       an App Store Connect API key: path to the .p8, its key ID, the issuer ID
# SKIP_NOTARIZE=1 signs only (local test builds; Gatekeeper then still blocks a downloaded copy).
set -e
APP=${1:?usage: sign.sh path/to/MultiClaude.app}
cd "${0:A:h}"

if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY=$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application: [^"]+)".*/\1/p' | head -n 1)
fi
[[ -n "$SIGN_IDENTITY" ]] || { echo "No Developer ID Application identity found"; exit 1; }
echo "Signing with: $SIGN_IDENTITY"

# Hardened runtime is required for notarization. The entitlements keep what MultiClaude needs
# with it on: Apple Events (sign-in relay, lid helper prompt).
opts=(--force --options runtime --timestamp --sign "$SIGN_IDENTITY")
codesign "${opts[@]}" --identifier me.somalabs.multiclaude.cli "$APP/Contents/Helpers/multiclaude"
codesign "${opts[@]}" --identifier me.somalabs.multiclaude.helper "$APP/Contents/MacOS/MultiClaudeHelper"
codesign "${opts[@]}" --entitlements MultiClaude.entitlements "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

[[ "$SKIP_NOTARIZE" == 1 ]] && { echo "Signed (not notarized)"; exit 0; }

if [[ -n "$NOTARY_PROFILE" ]]; then
  auth=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "$NOTARY_KEY" && -n "$NOTARY_KEY_ID" && -n "$NOTARY_ISSUER" ]]; then
  auth=(--key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER")
else
  echo "Set NOTARY_PROFILE, or NOTARY_KEY + NOTARY_KEY_ID + NOTARY_ISSUER (or SKIP_NOTARIZE=1)"; exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto -c -k --norsrc --noextattr --noqtn --keepParent "$APP" "$tmp/notarize.zip"
out=$(xcrun notarytool submit "$tmp/notarize.zip" "${auth[@]}" --wait --output-format json)
echo "$out"
id=$(echo "$out" | plutil -extract id raw -o - -)
result=$(echo "$out" | plutil -extract status raw -o - -)
if [[ "$result" != "Accepted" ]]; then
  xcrun notarytool log "$id" "${auth[@]}" || true
  echo "Notarization failed: $result"; exit 1
fi
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"
echo "Signed, notarized and stapled"
