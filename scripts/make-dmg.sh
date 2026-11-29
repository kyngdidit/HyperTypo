#!/bin/bash
# Упаковка HyperTypo.app в образ диска: окно со значком приложения, стрелкой и папкой «Программы».
# Использует create-dmg (brew install create-dmg); без него — простой образ через hdiutil.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/HyperTypo.app"
DMG="build/HyperTypo.dmg"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
[ -d "$APP" ] || { echo "Нет $APP — сначала scripts/build-app.sh" >&2; exit 1; }
rm -f "$DMG"

made=0
if command -v create-dmg >/dev/null 2>&1; then
  # оформление окна делается через Finder (AppleScript); на сервере сборки это иногда не удаётся —
  # тогда ниже соберём простой образ
  if create-dmg \
      --volname "HyperTypo" \
      --background "Resources/dmg/background.png" \
      --window-pos 200 120 --window-size 640 400 \
      --icon-size 112 \
      --icon "HyperTypo.app" 160 200 \
      --app-drop-link 480 200 \
      --hide-extension "HyperTypo.app" \
      --no-internet-enable \
      "$DMG" "$APP"; then
    made=1
  else
    echo "create-dmg не справился — делаю простой образ" >&2
    rm -f "$DMG"
  fi
fi

if [ "$made" = "0" ]; then
  STAGE="$(mktemp -d)"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  hdiutil create -volname "HyperTypo" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
  rm -rf "$STAGE"
fi

if [ "$SIGN_IDENTITY" != "-" ]; then
  codesign --force --sign "$SIGN_IDENTITY" "$DMG"
fi
hdiutil verify "$DMG"
shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "✓ $DMG"
