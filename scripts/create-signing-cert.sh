#!/usr/bin/env bash
# Creates a self-signed code-signing certificate for local MacQoL builds. Run it once.
#
# macOS ties privacy permissions such as Accessibility to an app's code signature. An ad-hoc
# signature changes with every build, so each rebuild loses the permission. Signing every build
# with the same certificate keeps it. The certificate is only for this Mac: nobody else trusts it,
# and it can't be used to distribute or notarize apps.
#
# Usage:   ./scripts/create-signing-cert.sh
# Remove:  Keychain Access → search "MacQoL Local Signing" → delete the certificate and its key.
set -euo pipefail

NAME="${MACQOL_SIGN_IDENTITY:-MacQoL Local Signing}"
KEYCHAIN="${MACQOL_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
# The system LibreSSL: PKCS#12 files from OpenSSL 3 (e.g. Homebrew's) use defaults `security import` can't read
OPENSSL=/usr/bin/openssl

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "A certificate named \"$NAME\" is already in $(basename "$KEYCHAIN"). Nothing to do."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

echo "Creating a self-signed code-signing certificate \"$NAME\"…"
"$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -config "$WORK/cert.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

# A throwaway password protects the key only while it sits in the temporary folder
P12_PASS="$("$OPENSSL" rand -hex 16)"
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/identity.p12" -passout "pass:$P12_PASS" 2>/dev/null

echo "Adding it to $(basename "$KEYCHAIN")…"
security import "$WORK/identity.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign >/dev/null

echo "Done: ./build.sh now signs with \"$NAME\"."
echo "The next build may ask whether codesign may use the key; choose \"Always Allow\"."
echo "Grant MacQoL Accessibility once more after installing that build; later rebuilds keep it."
