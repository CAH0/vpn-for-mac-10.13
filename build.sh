#!/bin/bash
#
# build.sh — сборка XrayVPN.app без Xcode (только Command Line Tools).
#
#   bash build.sh
#
# Требования:
#   - macOS 10.13+ с установленными Command Line Tools (xcode-select --install)
#   - Resources/xray (см. scripts/fetch-xray.sh)
#
# Результат: build/XrayVPN.app, ad-hoc подпись (codesign --deep -s -).
#

set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="XrayVPN"
BUILD_DIR="${ROOT}/build"
APP="${BUILD_DIR}/${APP_NAME}.app"
CONTENTS="${APP}/Contents"
MACOS_DIR="${CONTENTS}/MacOS"
RESOURCES_DIR="${CONTENTS}/Resources"

ARCH="x86_64"
MIN_MACOS="10.13"

echo "==> Проверка инструментов"
if ! command -v clang >/dev/null 2>&1; then
    echo "error: clang не найден. Установите Command Line Tools:" >&2
    echo "       xcode-select --install" >&2
    exit 1
fi

SDK_PATH=""
if command -v xcrun >/dev/null 2>&1; then
    SDK_PATH="$(xcrun --sdk macosx --show-sdk-path 2>/dev/null || true)"
fi

SDK_FLAGS=()
if [ -n "${SDK_PATH}" ]; then
    SDK_FLAGS=(-isysroot "${SDK_PATH}")
    echo "    SDK: ${SDK_PATH}"
else
    echo "    SDK: системный по умолчанию (xcrun недоступен)" >&2
fi

echo "==> Проверка xray"
XRAY_SRC="${ROOT}/Resources/xray"
if [ ! -f "${XRAY_SRC}" ]; then
    cat >&2 <<'EOF'
error: Resources/xray не найден.

Скачайте бинарник:
    bash scripts/fetch-xray.sh

Скрипт по умолчанию берёт Xray-core v1.7.5 (собран Go 1.20, работает на 10.13).
EOF
    exit 1
fi

if command -v otool >/dev/null 2>&1; then
    MINOS="$(otool -l "${XRAY_SRC}" | awk '
        /LC_BUILD_VERSION/ { build=1; next }
        build && /minos/ { print $2; exit }
        /LC_VERSION_MIN_MACOSX/ { vmin=1; next }
        vmin && /version/ { print $2; exit }
    ')"
    if [ -n "${MINOS}" ]; then
        MAJOR="${MINOS%%.*}"
        REST="${MINOS#*.}"
        MINOR="${REST%%.*}"
        case "${MAJOR}" in ''|*[!0-9]*) MAJOR=0 ;; esac
        case "${MINOR}" in ''|*[!0-9]*) MINOR=0 ;; esac
        echo "    xray minimum macOS: ${MINOS}"
        if [ "${MAJOR}" -gt 10 ] || { [ "${MAJOR}" -eq 10 ] && [ "${MINOR}" -gt 13 ]; }; then
            echo "error: бинарник xray требует macOS ${MINOS}, а цель — 10.13." >&2
            echo "       Возьмите Xray-core v1.7.5 (Go 1.20): XRAY_VERSION=1.7.5 bash scripts/fetch-xray.sh" >&2
            exit 1
        fi
    fi
fi

echo "==> Сборка бандла"
rm -rf "${APP}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${ROOT}/Resources/Info.plist" "${CONTENTS}/Info.plist"
printf 'APPL????' > "${CONTENTS}/PkgInfo"
if command -v plutil >/dev/null 2>&1; then
    plutil -lint "${CONTENTS}/Info.plist" >/dev/null
fi

install -m 755 "${XRAY_SRC}" "${RESOURCES_DIR}/xray"
if [ -f "${ROOT}/Resources/LICENSE.xray" ]; then
    install -m 644 "${ROOT}/Resources/LICENSE.xray" "${RESOURCES_DIR}/LICENSE.xray"
fi

SOURCES=(
    "${ROOT}/src/main.m"
    "${ROOT}/src/AppDelegate.m"
    "${ROOT}/src/MainWindowController.m"
    "${ROOT}/src/Server.m"
    "${ROOT}/src/SubscriptionManager.m"
    "${ROOT}/src/XrayConfigBuilder.m"
    "${ROOT}/src/XrayProcessController.m"
    "${ROOT}/src/SystemProxyManager.m"
    "${ROOT}/src/Utils.m"
)

# ${arr[@]+"${arr[@]}"} — совместимость с bash 3.2 из 10.13:
# пустой массив при set -u иначе даёт "unbound variable".
clang \
    -fobjc-arc \
    -fblocks \
    -O2 \
    -g0 \
    -mmacosx-version-min="${MIN_MACOS}" \
    -arch "${ARCH}" \
    ${SDK_FLAGS[@]+"${SDK_FLAGS[@]}"} \
    -Wall \
    -Wextra \
    -Wno-unused-parameter \
    -Wno-deprecated-declarations \
    -framework Cocoa \
    "${SOURCES[@]}" \
    -o "${MACOS_DIR}/${APP_NAME}"

echo "==> Подпись (ad-hoc)"
if command -v codesign >/dev/null 2>&1; then
    # Сначала вложенный бинарник, затем бандл целиком.
    codesign --force --sign - "${RESOURCES_DIR}/xray"
    codesign --force --deep --sign - "${APP}"
    if ! codesign --verify --deep --strict "${APP}"; then
        echo "warning: codesign --verify не прошёл; приложение всё равно может запускаться." >&2
    fi
    xattr -cr "${APP}" || true
    touch "${APP}"
else
    echo "warning: codesign не найден — бандл останется неподписанным." >&2
fi

echo
echo "Готово: ${APP}"
echo "Запуск: open \"${APP}\""
echo
echo "Если Gatekeeper блокирует первый запуск:"
echo "  xattr -cr \"${APP}\""
echo "  затем Правый клик → Открыть (или Системные настройки → Защита и безопасность → Всё равно открыть)."
