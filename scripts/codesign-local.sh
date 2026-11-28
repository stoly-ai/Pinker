#!/bin/bash
set -euo pipefail

project_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
signed_derived_data="$project_root/DerivedData/SignedBuild"
identity_name="PixelPet Local Development"
bundle_id="ai.stoly.PixelPet"

usage() {
    cat <<'EOF'
Usage:
  scripts/codesign-local.sh init
  scripts/codesign-local.sh build [Debug|Release]

init creates and trusts a persistent code-signing identity in your default
user keychain. Reuse that identity for permission-retention checks.
build creates and verifies the signed app under DerivedData/SignedBuild/Build/Products.
EOF
}

find_identity() {
    /usr/bin/security find-identity "$@" -p codesigning "$keychain" |
        /usr/bin/awk -v name="$identity_name" '
            length($2) == 40 && $2 ~ /^[[:xdigit:]]+$/ && index($0, "\"" name "\"") {
                if (!seen[$2]++) print toupper($2)
            }'
}

create_identity() {
    local scratch="$1"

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

    /usr/bin/openssl genrsa -out "$scratch/identity.pem" 3072
    /usr/bin/openssl req -new -x509 -sha256 -days 3650 \
        -config "$scratch/openssl.cnf" -key "$scratch/identity.pem" -out "$scratch/certificate.pem"
    # Import the PEM key and certificate from a private, short-lived directory.
    /bin/cat "$scratch/certificate.pem" >> "$scratch/identity.pem"
    /usr/bin/security import "$scratch/identity.pem" -k "$keychain" \
        -f pemseq -t agg -x -T /usr/bin/codesign
}

initialize_identity() (
    if [[ -n "$identity" ]]; then
        printf 'Using existing signing identity %s\n' "$identity"
        return
    fi

    local scratch matching_identity fingerprint
    umask 077
    scratch="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/pixelpet-sign.XXXXXX")"
    trap '/bin/rm -rf -- "$scratch"' EXIT

    if /usr/bin/security find-certificate -a -p -c "$identity_name" "$keychain" \
        > "$scratch/certificate.pem" 2>/dev/null && [[ -s "$scratch/certificate.pem" ]]; then
        matching_identity="$(find_identity)"
        fingerprint="$(/usr/bin/openssl x509 -in "$scratch/certificate.pem" -noout -fingerprint -sha1 |
            /usr/bin/awk -F= '{gsub(/:/, "", $2); print toupper($2)}')"
        if [[ -z "$matching_identity" || "$matching_identity" != "$fingerprint" ]] ||
            [[ "$(/usr/bin/grep -c '^-----BEGIN CERTIFICATE-----$' "$scratch/certificate.pem")" != 1 ]]; then
            printf 'Cannot uniquely match the existing PixelPet certificate to its private key. Check Keychain Access.\n' >&2
            return 1
        fi
        printf 'Completing code-signing trust for the existing PixelPet identity.\n'
    else
        create_identity "$scratch"
    fi

    /usr/bin/security add-trusted-cert -p codeSign -k "$keychain" "$scratch/certificate.pem"
    identity="$(find_identity -v)"
    if [[ -z "$identity" || "$identity" == *$'\n'* ]]; then
        printf 'Could not find a unique valid PixelPet signing identity.\n' >&2
        return 1
    fi
    printf 'Ready to use signing identity %s\n' "$identity"
)

build_signed_app() {
    local configuration="$1"
    local app_path="$signed_derived_data/Build/Products/$configuration/PixelPet.app"
    local test_bundle

    if [[ -z "$identity" ]]; then
        printf 'Run %s init once to create the local signing identity.\n' "$0" >&2
        return 1
    fi

    /usr/bin/xcodebuild -project "$project_root/PixelPet.xcodeproj" -scheme PixelPet \
        -configuration "$configuration" -destination "platform=macOS,arch=$(/usr/bin/uname -m)" \
        -derivedDataPath "$signed_derived_data" build \
        CODE_SIGNING_ALLOWED=NO ENABLE_DEBUG_DYLIB=NO ONLY_ACTIVE_ARCH=YES
    test_bundle="$(/usr/bin/find "$app_path" -iname '*.xctest' -print -quit)"
    if [[ -n "$test_bundle" ]]; then
        printf 'Refusing to sign an app containing a test bundle: %s\n' "$test_bundle" >&2
        return 1
    fi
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
identity="$(find_identity -v)"
if [[ "$identity" == *$'\n'* ]]; then
    printf 'Multiple PixelPet signing identities exist. Select a single valid identity in Keychain Access before building.\n' >&2
    exit 1
fi

case "$1" in
    init) initialize_identity ;;
    build) build_signed_app "${2:-Debug}" ;;
esac
