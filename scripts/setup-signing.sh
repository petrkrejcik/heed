#!/usr/bin/env bash
# Create and trust a local self-signed code-signing certificate in your login Keychain so every local rebuild of
# Heed Fork keeps the same code-signing identity and macOS stops re-asking for folder / microphone permissions.
#
#   scripts/setup-signing.sh
#
# Idempotent: does nothing if the certificate is already present and valid.
# HEED_CODESIGN_IDENTITY overrides the certificate name (default "Heed Local Dev").
set -euo pipefail

name="${HEED_CODESIGN_IDENTITY:-Heed Local Dev}"
keychain="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$keychain" 2>/dev/null | grep -Fq "\"$name\""; then
  echo "setup-signing: \"$name\" is already a valid code-signing identity:"
  security find-identity -v -p codesigning "$keychain" | grep -F "\"$name\""
  exit 0
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
chmod 700 "$tmp"

cat >"$tmp/cert.cfg" <<EOF
[ req ]
distinguished_name = dn
x509_extensions    = codesign_ext
prompt             = no

[ dn ]
CN = $name

[ codesign_ext ]
basicConstraints = critical, CA:FALSE
keyUsage         = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

# Use macOS's built-in /usr/bin/openssl (LibreSSL) so the PKCS#12 file is always accepted by `security import`
# regardless of any Homebrew OpenSSL 3/4 on PATH.
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$tmp/key.pem" \
  -out "$tmp/cert.pem" \
  -days 3650 \
  -config "$tmp/cert.cfg" 2>/dev/null

pass="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl pkcs12 -export \
  -inkey "$tmp/key.pem" \
  -in "$tmp/cert.pem" \
  -out "$tmp/identity.p12" \
  -passout "pass:$pass"

# -T /usr/bin/codesign lets codesign use the private key without prompting on every rebuild.
security import "$tmp/identity.p12" \
  -k "$keychain" \
  -P "$pass" \
  -T /usr/bin/codesign \
  -T /usr/bin/security

echo "setup-signing: macOS will ask once (Touch ID / password) to trust \"$name\" for code signing..."
security add-trusted-cert -p codeSign -k "$keychain" "$tmp/cert.pem"

if security find-identity -v -p codesigning "$keychain" | grep -Fq "\"$name\""; then
  echo "setup-signing: ready! Valid identity:"
  security find-identity -v -p codesigning "$keychain" | grep -F "\"$name\""
  echo "setup-signing: re-sign your installed app now with: scripts/install-local.sh --no-build"
else
  echo "setup-signing: certificate imported, but not yet listed as valid. Open Keychain Access -> \"$name\" -> Trust -> Code Signing: Always Trust." >&2
  exit 1
fi
