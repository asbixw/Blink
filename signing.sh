# Sourced by build.sh. Creates (once) and unlocks a private keychain holding a self-signed code-signing key.
# It is only in the keychain search list while signing. The certificate is not trusted system-wide.
D="$HOME/Library/Application Support/Blink-signing"; KC="$D/blink.keychain-db"
if [ ! -f "$D/id" ]; then
  mkdir -p "$D"; chmod 700 "$D"; T=$(mktemp -d); (umask 077; /usr/bin/openssl rand -hex 24 > "$D/pass"); PW=$(cat "$D/pass")
  printf '[req]\ndistinguished_name=n\nx509_extensions=e\nprompt=no\n[n]\nCN=Blink Local Signing\n[e]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\n' > "$T/c"
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$T/c" -keyout "$T/k" -out "$T/crt" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$T/k" -in "$T/crt" -out "$T/p12" -passout "pass:$PW"
  rm -f "$KC"; security create-keychain -p "$PW" "$KC"; security unlock-keychain -p "$PW" "$KC"
  security import "$T/p12" -f pkcs12 -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KC" >/dev/null
  /usr/bin/openssl x509 -in "$T/crt" -noout -fingerprint -sha1 | sed 's/.*=//;s/://g' > "$D/id"; rm -rf "$T"
fi
ID=$(cat "$D/id"); OLD=$(security list-keychains -d user | sed 's/^ *"//;s/"$//')
restore_keychains() { printf '%s\n' "$OLD" | tr '\n' '\0' | xargs -0 security list-keychains -d user -s; }
trap restore_keychains EXIT
security unlock-keychain -p "$(cat "$D/pass")" "$KC"
{ printf '%s\n' "$OLD"; printf '%s\n' "$KC"; } | tr '\n' '\0' | xargs -0 security list-keychains -d user -s
