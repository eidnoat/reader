#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

KEYSTORE_PATH="${READER_KEYSTORE_PATH:-$HOME/.config/eidnoat-reader/reader.keystore}"
KEY_ALIAS="${READER_KEY_ALIAS:-reader}"
KEYSTORE_PROPS="$REPO_ROOT/android/keystore.properties"
FORCE=false
PRINT_CI_ENV=false

for arg in "$@"; do
  case "$arg" in
    --force) FORCE=true ;;
    --print-ci-env) PRINT_CI_ENV=true ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

mkdir -p "$(dirname "$KEYSTORE_PATH")"
mkdir -p "$(dirname "$KEYSTORE_PROPS")"

if [[ -f "$KEYSTORE_PATH" && "$FORCE" != "true" ]]; then
  echo "Fixed keystore already exists at: $KEYSTORE_PATH (keeping intact)"
  if [[ -f "$KEYSTORE_PROPS" ]]; then
    PASSWORD="$(grep -E '^storePassword=' "$KEYSTORE_PROPS" | cut -d= -f2-)"
  elif [[ -n "${READER_KEYSTORE_PASSWORD:-}" ]]; then
    PASSWORD="$READER_KEYSTORE_PASSWORD"
  else
    echo "Error: keystore exists at $KEYSTORE_PATH, but $KEYSTORE_PROPS and READER_KEYSTORE_PASSWORD are missing." >&2
    exit 1
  fi
else
  if [[ -n "${READER_KEYSTORE_PASSWORD:-}" ]]; then
    PASSWORD="$READER_KEYSTORE_PASSWORD"
  else
    PASSWORD="$(openssl rand -hex 24)"
  fi

  if command -v keytool >/dev/null 2>&1; then
    rm -f "$KEYSTORE_PATH"
    keytool -genkeypair \
      -v \
      -storetype PKCS12 \
      -keystore "$KEYSTORE_PATH" \
      -alias "$KEY_ALIAS" \
      -keyalg RSA \
      -keysize 4096 \
      -validity 10000 \
      -storepass "$PASSWORD" \
      -keypass "$PASSWORD" \
      -dname "CN=Reader, OU=Mobile, O=eidnoat, C=CN" >/dev/null 2>&1
  else
    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT
    openssl req -x509 \
      -newkey rsa:4096 \
      -sha256 \
      -days 10000 \
      -nodes \
      -subj "/CN=Reader/OU=Mobile/O=eidnoat/C=CN" \
      -keyout "$TMP_DIR/key.pem" \
      -out "$TMP_DIR/cert.pem" >/dev/null 2>&1
    openssl pkcs12 -export \
      -inkey "$TMP_DIR/key.pem" \
      -in "$TMP_DIR/cert.pem" \
      -name "$KEY_ALIAS" \
      -out "$KEYSTORE_PATH" \
      -passout "pass:$PASSWORD"
  fi
  chmod 600 "$KEYSTORE_PATH"
  echo "Created new fixed PKCS12 keystore at: $KEYSTORE_PATH"
fi

cat > "$KEYSTORE_PROPS" <<EOF
storeFile=$KEYSTORE_PATH
storePassword=$PASSWORD
keyAlias=$KEY_ALIAS
keyPassword=$PASSWORD
EOF
chmod 600 "$KEYSTORE_PROPS"

SHA256_FP="$(
  openssl pkcs12 -in "$KEYSTORE_PATH" -clcerts -nokeys -passin "pass:$PASSWORD" 2>/dev/null \
    | openssl x509 -noout -fingerprint -sha256 \
    | sed 's/.*=//;s/://g' \
    | tr '[:lower:]' '[:upper:]'
)"

echo "Keystore properties : $KEYSTORE_PROPS (mode 600)"
echo "Key Alias           : $KEY_ALIAS"
echo "Cert SHA-256        : $SHA256_FP"

if [[ "$PRINT_CI_ENV" == "true" ]]; then
  echo ""
  echo "READER_KEYSTORE_BASE64=$(base64 -w0 "$KEYSTORE_PATH")"
  echo "READER_KEYSTORE_PASSWORD=$PASSWORD"
  echo "READER_KEY_ALIAS=$KEY_ALIAS"
  echo "READER_KEY_PASSWORD=$PASSWORD"
  echo "READER_SIGNING_CERT_SHA256=$SHA256_FP"
fi
