#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
identity_name="PixelPet Local Development"
bundle_id="ai.stoly.PixelPet"

usage() {
    cat <<'EOF'
Usage:
  scripts/codesign-local.sh init
  scripts/codesign-local.sh build [Debug|Release]

init creates and trusts a persistent code-signing identity in your default
user keychain. Reuse that identity for permission-retention checks.
build creates and verifies the signed app under DerivedData/Build/Products.
EOF
}

find_identity() {
    /usr/bin/security find-identity -v -p codesigning "$keychain" |
        /usr/bin/awk -v name="$identity_name" 'index($0, "\"" name "\"") {print $2}'
}

initialize_identity() (
    if [[ -n "$identity" ]]; then
        printf 'Using existing signing identity %s\n' "$identity"
        return
    fi

    if /usr/bin/security find-certificate -c "$identity_name" "$keychain" >/dev/null 2>&1; then
        printf 'A PixelPet certificate already exists but its signing identity is unavailable. Check its trust and private key in Keychain Access.\n' >&2
        return 1
    fi

    local scratch p12_password
    umask 077
    scratch="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/pixelpet-sign.XXXXXX")"
    trap '/bin/rm -rf -- "$scratch"' EXIT
    p12_password="$(/usr/bin/openssl rand -hex 24)"

    cat > "$scratch/openssl.cnf" <<EOF
[req]
distinguished_name = subject
prompt = no
x509_extensions = signing
[subject]
CN = $identity_name
[signing]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
EOF

    /usr/bin/openssl req -new -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
        -config "$scratch/openssl.cnf" -keyout "$scratch/key.pem" -out "$scratch/certificate.pem"
    PIXELPET_P12_PASSWORD="$p12_password" /usr/bin/openssl pkcs12 -export \
        -name "$identity_name" -inkey "$scratch/key.pem" -in "$scratch/certificate.pem" \
        -out "$scratch/identity.p12" -passout env:PIXELPET_P12_PASSWORD
    /usr/bin/security import "$scratch/identity.p12" -k "$keychain" \
        -f pkcs12 -P "$p12_password" -T /usr/bin/codesign
    /usr/bin/security add-trusted-cert -p codeSign -k "$keychain" "$scratch/certificate.pem"
    identity="$(find_identity)"
    if [[ -z "$identity" || "$identity" == *$'\n'* ]]; then
        printf 'Could not find a unique valid PixelPet signing identity.\n' >&2
        return 1
    fi
    printf 'Created signing identity %s\n' "$identity"
)

build_signed_app() {
    local configuration="$1"
    local app_path="$project_root/DerivedData/Build/Products/$configuration/PixelPet.app"

    if [[ -z "$identity" ]]; then
        printf 'Run %s init once to create the local signing identity.\n' "$0" >&2
        return 1
    fi

    /usr/bin/xcodebuild -project "$project_root/PixelPet.xcodeproj" -scheme PixelPet \
        -configuration "$configuration" -destination "platform=macOS,arch=$(/usr/bin/uname -m)" \
        -derivedDataPath "$project_root/DerivedData" build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES
    /usr/bin/codesign --force --sign "$identity" --keychain "$keychain" --options runtime \
        --timestamp=none --entitlements "$project_root/Config/PixelPet.entitlements" \
        --requirements "=designated => identifier \"$bundle_id\" and certificate leaf = H\"$identity\"" \
        "$app_path"
    /usr/bin/codesign --verify --strict --verbose=2 "$app_path"
    /usr/bin/codesign --display --requirements - "$app_path"
    printf 'Signed app: %s\n' "$app_path"
}

case "${1:-}" in
    -h|--help)
        usage
        exit 0
        ;;
    init)
        if [[ "$#" -ne 1 ]]; then usage >&2; exit 2; fi
        ;;
    build)
        if [[ "$#" -gt 2 || ( "${2:-Debug}" != Debug && "${2:-Debug}" != Release ) ]]; then
            usage >&2
            exit 2
        fi
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

keychain="$(/usr/bin/security default-keychain | /usr/bin/sed -E 's/^ *"//; s/"$//')"
identity="$(find_identity)"
if [[ "$identity" == *$'\n'* ]]; then
    printf 'Multiple PixelPet signing identities exist. Select a single valid identity in Keychain Access before building.\n' >&2
    exit 1
fi

case "$1" in
    init) initialize_identity ;;
    build) build_signed_app "${2:-Debug}" ;;
esac
