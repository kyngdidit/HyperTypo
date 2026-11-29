#!/bin/bash
# Создать собственный (самоподписанный) сертификат подписи кода — вариант без аккаунта Apple Developer.
#
# Зачем: macOS привязывает выданный «Универсальный доступ» к подписи приложения. Если каждую версию
# подписывать одним и тем же сертификатом, пользователям НЕ придётся выдавать доступ заново после
# обновления. (Предупреждение Gatekeeper при первом запуске это не убирает — для этого нужна нотаризация.)
#
# Запуск: scripts/create-signing-cert.sh — работает на macOS и Linux, нужен только openssl.
# Результат — в папке signing/ (она в .gitignore и никогда не попадает в репозиторий).
set -euo pipefail
umask 077
cd "$(dirname "$0")/.."

NAME="${1:-HyperTypo Self-Signed}"
OUT="signing"
mkdir -p "$OUT"
if [ -e "$OUT/cert.p12" ]; then
  echo "Уже есть $OUT/cert.p12. Новый сертификат = пользователям заново выдавать доступ. Удалите файл вручную, если уверены." >&2
  exit 1
fi

cat > "$OUT/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
[ ext ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -nodes \
  -config "$OUT/openssl.cnf" -keyout "$OUT/key.pem" -out "$OUT/cert.pem" 2>/dev/null

PASS="$(openssl rand -hex 24)"
# формат, который понимает «Связка ключей» macOS (OpenSSL 3 по умолчанию шифрует иначе)
LEGACY=()
if openssl version | grep -q '^OpenSSL 3'; then
  LEGACY=(-legacy -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1)
fi
openssl pkcs12 -export "${LEGACY[@]}" -name "$NAME" -inkey "$OUT/key.pem" -in "$OUT/cert.pem" \
  -out "$OUT/cert.p12" -passout "pass:$PASS"
rm -f "$OUT/key.pem" "$OUT/openssl.cnf"     # закрытый ключ остаётся только внутри cert.p12
printf '%s' "$PASS" > "$OUT/password.txt"
base64 < "$OUT/cert.p12" | tr -d '\n' > "$OUT/cert.p12.base64"

cat <<EOF

✓ Сертификат «$NAME» создан (действует 10 лет):
    $OUT/cert.p12          — сертификат с закрытым ключом
    $OUT/password.txt      — пароль к нему
    $OUT/cert.p12.base64   — то же в виде текста для GitHub

Добавьте секреты в репозиторий: Settings → Secrets and variables → Actions → New repository secret
    MACOS_CERT_P12          = содержимое $OUT/cert.p12.base64
    MACOS_CERT_PASSWORD     = содержимое $OUT/password.txt
    MACOS_SIGN_IDENTITY     = $NAME
    MACOS_CERT_SELF_SIGNED  = 1

ВАЖНО:
  • Сохраните cert.p12 и пароль в менеджере паролей. Потеряете — следующая версия будет
    подписана другим сертификатом, и всем придётся заново выдавать «Универсальный доступ».
  • Никому не передавайте и не загружайте эти файлы: с ними можно подписать программу от имени HyperTypo.
  • После добавления секретов удалите папку $OUT/ с компьютера.
EOF
