#!/bin/bash
# Сборка HyperTypo.app (универсальная: Apple Silicon + Intel) и подпись.
#
# Переменные окружения:
#   VERSION        версия, например 1.0.0 (по умолчанию 0.0.0-dev)
#   SIGN_IDENTITY  имя сертификата подписи; пусто или "-" — ad-hoc подпись
#                  (запустится, но «Универсальный доступ» придётся выдавать заново после каждого обновления)
#   NOTARIZE       1 — подпись под нотаризацию (Developer ID: защищённая метка времени)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-0.0.0-dev}"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="build/HyperTypo.app"

echo "→ Сборка $VERSION ($BUILD)"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/HyperTypo"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/HyperTypo"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
cp Resources/dict_en.txt Resources/dict_ru.txt Resources/bigrams_en.tsv Resources/bigrams_ru.tsv "$APP/Contents/Resources/"
cp Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png Resources/MenuBarIconAlert.png Resources/MenuBarIconAlert@2x.png "$APP/Contents/Resources/"
iconutil -c icns Resources/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
plutil -lint "$APP/Contents/Info.plist"

echo "→ Подпись: ${SIGN_IDENTITY}"
# hardened runtime обязателен для нотаризации; приложению не нужны никакие entitlements:
# перехват клавиатуры и Accessibility разрешает пользователь в настройках, а не подпись
SIGN_ARGS=(--force --options runtime --sign "$SIGN_IDENTITY")
if [ "${NOTARIZE:-0}" = "1" ]; then SIGN_ARGS+=(--timestamp); else SIGN_ARGS+=(--timestamp=none); fi
codesign "${SIGN_ARGS[@]}" "$APP"
codesign --verify --strict --verbose=2 "$APP"
codesign -dvv "$APP" 2>&1 | grep -E "Identifier|Authority|Signature|Runtime" || true

file "$APP/Contents/MacOS/HyperTypo"
echo "✓ $APP"
