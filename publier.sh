#!/bin/sh
# Fabrique l'APK et le publie : la tablette propose ensuite la mise à jour.
# Commiter avant. La clé de signature reste sur ce PC.
set -e
cd "$(dirname "$0")"
N=$(($(date +%s) / 60))
./build-apk.sh --build-number=$N
cp build/app/outputs/flutter-apk/app-release.apk build/prof-maison.apk
git push -q origin main
gh release create v$N build/prof-maison.apk --title v$N --notes "$(git log -1 --pretty=%s)"
