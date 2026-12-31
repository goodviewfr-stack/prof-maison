#!/bin/sh
# Fabrique l'APK signé et le dépose là où l'appli PC le partage par QR code.
set -e
cd "$(dirname "$0")"
K="$HOME/.config/prof-maison"
if [ ! -f "$K/keystore.p12" ]; then
  mkdir -p "$K"
  (umask 077
   openssl rand -hex 16 | tr -d '\n' > "$K/password"
   openssl req -x509 -newkey rsa:2048 -nodes -days 10000 -subj "/CN=Prof Maison" -keyout "$K/key.pem" -out "$K/cert.pem" 2>/dev/null
   openssl pkcs12 -export -inkey "$K/key.pem" -in "$K/cert.pem" -name prof -passout "file:$K/password" -out "$K/keystore.p12"
   rm "$K/key.pem" "$K/cert.pem")
fi
KEYSTORE_PATH="$K/keystore.p12" KEYSTORE_PASSWORD="$(cat "$K/password")" \
  flutter build apk --release --target-platform android-arm64 "$@"
D="$HOME/.local/share/fr.goodview.prof_maison"
mkdir -p "$D"
cp build/app/outputs/flutter-apk/app-release.apk "$D/prof-maison.apk"
