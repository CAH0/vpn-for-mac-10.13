#!/bin/bash
#
# fetch-xray.sh — скачивает официальный Xray-core для darwin-amd64
# и кладёт его в Resources/xray.
#
#   bash scripts/fetch-xray.sh
#   XRAY_VERSION=1.8.3 bash scripts/fetch-xray.sh
#
# Почему по умолчанию 1.7.5:
#   official release v1.7.5 собран Go 1.20 — последним тулчейном,
#   который поддерживает macOS 10.13. Начиная с v1.8.4 release
#   собирается Go 1.21, а он требует macOS 10.15+.
#

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${XRAY_VERSION:-1.7.5}"
ASSET="Xray-macos-64.zip"
URL="https://github.com/XTLS/Xray-core/releases/download/v${VERSION}/${ASSET}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/xray-fetch.XXXXXX")"
cleanup() {
    rm -rf "${TMP_DIR}"
}
trap cleanup EXIT

echo "==> Xray-core v${VERSION}"
echo "    ${URL}"

if ! command -v curl >/dev/null 2>&1; then
    echo "error: curl не найден." >&2
    exit 1
fi
if ! command -v unzip >/dev/null 2>&1; then
    echo "error: unzip не найден." >&2
    exit 1
fi

curl --fail --location --retry 3 --tlsv1.2 \
     --output "${TMP_DIR}/${ASSET}" "${URL}"

echo "==> Распаковка"
unzip -q "${TMP_DIR}/${ASSET}" -d "${TMP_DIR}/unpacked"

XRAY="${TMP_DIR}/unpacked/xray"
if [ ! -f "${XRAY}" ]; then
    echo "error: в архиве нет файла xray." >&2
    exit 1
fi
chmod +x "${XRAY}"

echo "==> Проверка бинарника"
file "${XRAY}"
if command -v lipo >/dev/null 2>&1; then
    lipo -archs "${XRAY}"
    if ! lipo -archs "${XRAY}" | grep -q 'x86_64'; then
        echo "error: бинарник не содержит архитектуру x86_64." >&2
        exit 1
    fi
fi

if command -v otool >/dev/null 2>&1; then
    MINOS="$(otool -l "${XRAY}" | awk '
        /LC_BUILD_VERSION/ { build=1; next }
        build && /minos/ { print $2; exit }
        /LC_VERSION_MIN_MACOSX/ { vmin=1; next }
        vmin && /version/ { print $2; exit }
    ')"
    echo "    minimum macOS: ${MINOS:-не указан}"
    if [ -n "${MINOS}" ]; then
        MAJOR="${MINOS%%.*}"
        REST="${MINOS#*.}"
        MINOR="${REST%%.*}"
        case "${MAJOR}" in ''|*[!0-9]*) MAJOR=0 ;; esac
        case "${MINOR}" in ''|*[!0-9]*) MINOR=0 ;; esac
        if [ "${MAJOR}" -gt 10 ] || { [ "${MAJOR}" -eq 10 ] && [ "${MINOR}" -gt 13 ]; }; then
            echo "error: этот релиз требует macOS ${MINOS} и не запустится на 10.13." >&2
            echo "       Используйте XRAY_VERSION=1.7.5." >&2
            exit 1
        fi
    fi
fi

echo "==> Проверка запуска"
if ! "${XRAY}" -version; then
    echo "error: xray не запускается на этой машине." >&2
    echo "       Для 10.13 нужен релиз, собранный Go <= 1.20 (например, v1.7.5)." >&2
    exit 1
fi

install -m 755 "${XRAY}" "${ROOT}/Resources/xray"

if [ -f "${TMP_DIR}/unpacked/LICENSE" ]; then
    install -m 644 "${TMP_DIR}/unpacked/LICENSE" "${ROOT}/Resources/LICENSE.xray"
fi

echo
echo "Готово: ${ROOT}/Resources/xray"
if command -v shasum >/dev/null 2>&1; then
    echo -n "SHA-256: "
    shasum -a 256 "${ROOT}/Resources/xray" | awk '{print $1}'
fi
echo
echo "Дальше: bash build.sh"
