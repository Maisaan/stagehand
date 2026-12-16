#!/bin/bash
set -euo pipefail
if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
    cat <<'USAGE'
Usage: scripts/create-signing-identity.sh

Creates a self-signed code signing identity, valid for ten years, in your default keychain,
and trusts it for code signing only. build-app.sh then signs every build with it, so the
Accessibility grant survives rebuilds. Trusting it asks for your login password.
Running it again finishes an identity whose trust prompt was not answered, and does nothing
when the identity is already trusted.

Environment:
  STAGEHAND_SIGNING_IDENTITY  the identity's name (default "Stagehand Local Code Signing")
USAGE
    exit 0
fi
name="${STAGEHAND_SIGNING_IDENTITY:-Stagehand Local Code Signing}"
keychain="$(security default-keychain -d user | sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/')"

identity_hash() {
    security find-identity "$@" -p codesigning "$keychain" | wanted="\"$name\"" awk '
        {
            line = $0
            sub(/^[[:space:]]*[0-9]+\)[[:space:]]+/, "", line)
            hash = substr(line, 1, 40)
            label = substr(line, 42)
            sub(/[[:space:]]+\([A-Z_]+\)$/, "", label)
            if (label == ENVIRON["wanted"] && found == "") found = hash
        }
        END { if (found != "") print found }'
}

certificate_with_hash() {
    security find-certificate -a -Z -p -c "$name" "$keychain" | wanted="$1" awk '
        /^SHA-1 hash:/ { selected = ($3 == ENVIRON["wanted"]); next }
        selected && /-----BEGIN CERTIFICATE-----/ { printing = 1 }
        printing { print }
        printing && /-----END CERTIFICATE-----/ { printing = 0; selected = 0 }'
}

trust_certificate() {
    printf 'Trusting "%s" for code signing. macOS will now ask for your login password.\n' "$name"
    if ! security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$1"; then
        printf 'The identity was not trusted. Run this script again to finish, or build-app.sh will fall back to another signature.\n' >&2
        exit 1
    fi
}

if [[ -n "$(identity_hash -v)" ]]; then
    printf 'Signing identity already exists and is trusted: %s\n' "$name"
    exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
trap 'exit 1' HUP INT TERM
untrusted_hash="$(identity_hash)"
if [[ -n "$untrusted_hash" ]]; then
    printf 'Found an untrusted signing identity: %s\n' "$name"
    certificate_with_hash "$untrusted_hash" > "$work/cert.pem"
    trust_certificate "$work/cert.pem"
    printf 'Trusted existing signing identity: %s\n' "$name"
    printf 'build-app.sh now signs with it. Rebuild and grant Accessibility once more for the new signature.\n'
    exit 0
fi
STAGEHAND_IDENTITY_PASSWORD="$(openssl rand -hex 16)"
export STAGEHAND_IDENTITY_PASSWORD
openssl req -x509 -newkey rsa:2048 -passout env:STAGEHAND_IDENTITY_PASSWORD -days 3650 -subj "/CN=$name" \
    -addext "basicConstraints=critical,CA:false" \
    -addext "keyUsage=critical,digitalSignature" \
    -addext "extendedKeyUsage=critical,codeSigning" \
    -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "$name" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
    -passin env:STAGEHAND_IDENTITY_PASSWORD -passout env:STAGEHAND_IDENTITY_PASSWORD -out "$work/identity.p12"
security import "$work/identity.p12" -k "$keychain" -P "$STAGEHAND_IDENTITY_PASSWORD" >/dev/null
unset STAGEHAND_IDENTITY_PASSWORD
printf 'Imported signing identity: %s\n' "$name"
trust_certificate "$work/cert.pem"
printf 'Created signing identity: %s\n' "$name"
printf 'build-app.sh now signs with it. Rebuild and grant Accessibility once more for the new signature.\n'
