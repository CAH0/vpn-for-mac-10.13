#!/bin/bash
#
# reset-proxy.sh — аварийный сброс системного SOCKS-прокси.
# Нужен, если приложение упало/было убито и оставило прокси включённым.
#
#   bash scripts/reset-proxy.sh
#
# Скрипт выключает SOCKS-прокси на всех активных сетевых сервисах.
# Требуются права администратора.
#

set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "Скрипт выключает SOCKS-прокси на всех сетевых сервисах."
    echo "Потребуется пароль администратора."
    echo
fi

SERVICES="$(/usr/sbin/networksetup -listallnetworkservices | /usr/bin/tail -n +2)"

if [ -z "${SERVICES}" ]; then
    echo "error: не удалось получить список сетевых сервисов." >&2
    exit 1
fi

SUDO="sudo"
if [ "$(id -u)" -eq 0 ]; then
    SUDO=""
fi

echo "==> Выключаю SOCKS-прокси"
while IFS= read -r service; do
    [ -z "${service}" ] && continue
    case "${service}" in
        \**) continue ;;   # сервис выключен
    esac
    echo "    ${service}"
    ${SUDO} /usr/sbin/networksetup -setsocksfirewallproxystate "${service}" off
done <<< "${SERVICES}"

# Снимок настроек, который хранит XrayVPN. Если bundle id меняли — поправьте.
if [ -n "${SUDO_USER:-}" ]; then
    sudo -u "${SUDO_USER}" /usr/bin/defaults delete com.example.xrayvpn ProxySnapshot 2>/dev/null || true
else
    /usr/bin/defaults delete com.example.xrayvpn ProxySnapshot 2>/dev/null || true
fi

echo
echo "==> Текущее состояние прокси (scutil):"
/usr/sbin/scutil --proxy || true

echo
echo "Готово. Если браузер всё ещё без интернета — перезапустите его."
