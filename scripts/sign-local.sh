#!/usr/bin/env bash
# Sign an assembled Heed.app bundle (and its Contents/Helpers/heed CLI) with a stable local code-signing certificate
# when one is in the login Keychain, falling back to an ad-hoc signature otherwise.
#
#   scripts/sign-local.sh path/to/Heed.app
#
# HEED_CODESIGN_IDENTITY picks the certificate name (default "Heed Local Dev"; set "-" to force ad-hoc).
# Run scripts/setup-signing.sh once to create and trust the local certificate so macOS remembers folder and microphone
# permissions across rebuilds.
set -euo pipefail

app="${1:?usage: scripts/sign-local.sh <path/to/Heed.app>}"
helper="$app/Contents/Helpers/heed"
identity="${HEED_CODESIGN_IDENTITY:-Heed Local Dev}"

has_identity() {
  security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"$1\""
}

if [ "$identity" != "-" ] && has_identity "$identity"; then
  codesign --force --sign "$identity" --timestamp=none "$helper"
  codesign --force --sign "$identity" --timestamp=none "$app"
  echo "sign-local: $app signed with \"$identity\""
else
  codesign --force --sign - "$helper"
  codesign --force --sign - "$app"
  if [ "$identity" != "-" ]; then
    echo "sign-local: \"$identity\" not in Keychain — ad-hoc signed (run scripts/setup-signing.sh once for stable macOS permissions)" >&2
  fi
fi
