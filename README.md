# XrayVPN — нативный клиент VLESS / VMess / Trojan для macOS 10.13

Нативное приложение на Objective-C + AppKit без сторонних зависимостей.
Подписка → список серверов → `config.json` → локальный Xray-core → системный
SOCKS5-прокси через `networksetup`.

> **Сразу важное уточнение:** последняя версия High Sierra — **10.13.6**.
> Версии «10.13.10» не существует. Проект целится в 10.13.x (x86_64),
> Deployment Target = `10.13`.

> **Честно о проверке:** этот репозиторий подготовлен в Windows-окружении,
> поэтому я не мог выполнить `clang`/`codesign` и запустить приложение на Mac.
> Код и скрипты написаны под SDK 10.13 и проверены статически; финальную сборку
> и прогон нужно сделать на самом High Sierra (см. чек-лист в конце).

---

## 1. Что умеет и чего не умеет

Умеет:

- загружать subscription URL (http/https), разбирать Base64-список
  `vless://`, `vmess://`, `trojan://`;
- показывать таблицу серверов, выбирать сервер, подключаться/отключаться;
- генерировать `config.json` для Xray-core;
- запускать `xray` из `Contents/Resources` от имени пользователя;
- ждать готовности SOCKS-порта `127.0.0.1:10808`, а не «спать 2 секунды»;
- включать/выключать системный SOCKS-прокси на **всех активных** сетевых
  сервисах (Wi-Fi, Ethernet, USB LAN и т.д.), а не только на двух захардкоженных;
- сохранять снимок прежних настроек прокси и восстанавливать его при отключении
  и выходе;
- показывать последние 100 строк лога Xray;
- жить в статус-баре и скрывать окно по закрытию;
- при аварийном завершении приложения предлагать сброс «залипшего» прокси.

Не умеет (осознанно):

- Reality (см. раздел 7 — там важный нюанс);
- TUN-режим, перехват всего трафика, kill switch;
- UDP через системный прокси (macOS SOCKS-прокси — это TCP; подробности в
  подводных камнях);
- автозапуск при логине, несколько профилей, редактирование серверов вручную;
- подпись Developer ID и notarization — приложение ad-hoc, запускается
  через «Правый клик → Открыть».

---

## 2. Структура проекта

```
vpn-for-mac-10.13/
├── XrayVPN.xcodeproj/           # обычный Xcode-проект (objectVersion 46, Xcode 9.4+)
├── src/
│   ├── main.m                   # NSApplication + делегат, без nib
│   ├── AppDelegate.h/.m         # жизненный цикл, меню, NSStatusItem
│   ├── MainWindowController.h/.m# окно, таблица, кнопки, лог, статусы
│   ├── Server.h/.m              # модель сервера + проверка поддерживаемости
│   ├── SubscriptionManager.h/.m # HTTP(S), Base64, разбор ссылок, кэш
│   ├── XrayConfigBuilder.h/.m   # Server → config.json
│   ├── XrayProcessController.h/.m # NSTask, stdout/stderr, readiness, stop
│   ├── SystemProxyManager.h/.m  # networksetup + osascript + snapshot
│   ├── Utils.h/.m               # Base64/percent/query, каталоги, TCP-check
│   └── Constants.h              # порт, имена файлов, ключи defaults
├── Resources/
│   ├── Info.plist               # deployment target, ATS, LSMinimumSystemVersion
│   └── xray                     # сюда кладётся бинарник (не коммитится)
├── examples/
│   ├── config-vless-ws-tls.json
│   ├── config-vmess-tcp.json
│   └── config-trojan-grpc-tls.json
├── scripts/
│   ├── fetch-xray.sh            # скачать официальный Xray под darwin-amd64
│   └── reset-proxy.sh           # аварийно выключить SOCKS-прокси
├── build.sh                     # сборка .app без Xcode
└── README.md
```

### Ответственность классов

| Класс | Ответственность | Ключевые решения |
|---|---|---|
| `AppDelegate` | `NSApplicationDelegate`, главное меню, `NSStatusItem`, корректное завершение | `NSSupportsSuddenTermination=false`, `applicationShouldTerminate` с `NSTerminateLater` |
| `MainWindowController` | вся UI-логика и состояние подключения | программная вёрстка (без Auto Layout), `NSTableView` cell-based, лог ровно 100 строк |
| `Server` | разобранная ссылка | `unsupportedReason` — единая точка отказа для Reality/транспортов |
| `SubscriptionManager` | сеть + парсинг | Base64 URL-safe/без padding, vmess-json, дедупликация, кэш |
| `XrayConfigBuilder` | JSON для Xray | только tcp/ws/grpc + none/tls, явные private CIDR вместо `geoip:private` |
| `XrayProcessController` | дочерний процесс | `NSTask` + два `NSPipe`, построчная сборка лога, ожидание порта, SIGTERM→SIGKILL |
| `SystemProxyManager` | системный прокси | `networksetup`, один запрос прав на пачку команд, snapshot/restore |

Почему **не** Swift: Xcode 9.4 — последний на 10.13, Swift 4.1, а `NSApplication`
и `NSTask` в Objective-C собираются тем же clang без зависимости от Swift-runtime.
Почему **не** SPM: на 10.13 нет нормального `swift build` под старый SDK, а
Xcode-проект и `clang` работают предсказуемо.

---

## 3. Сборка

### 3.1. Подготовка

На Mac с 10.13:

```bash
xcode-select --install        # Command Line Tools (Xcode целиком не обязателен)
```

Скачать Xray-core (по умолчанию v1.7.5):

```bash
bash scripts/fetch-xray.sh
```

Если вы скачали репозиторий архивом и потерялись права на запуск:

```bash
chmod +x build.sh scripts/*.sh
```

Скрипт:

- качает `Xray-macos-64.zip` с GitHub Releases;
- проверяет `x86_64` и `LC_BUILD_VERSION minos`;
- запускает `xray -version` (то есть проверяет, что бинарник реально стартует);
- копирует `xray` и `LICENSE` в `Resources/`.

### 3.2. Сборка без Xcode

```bash
bash build.sh
open build/XrayVPN.app
```

`build.sh`:

- собирает все `.m` одним вызовом `clang` с `-fobjc-arc`;
- `-mmacosx-version-min=10.13 -arch x86_64`;
- копирует `Info.plist`, `PkgInfo`, `xray`;
- подписывает ad-hoc: сначала вложенный `xray`, затем бандл
  `codesign --force --deep --sign -`;
- проверяет подпись `codesign --verify --deep --strict`;
- снимает quarantine (`xattr -cr`).

### 3.3. Сборка через Xcode

Открыть `XrayVPN.xcodeproj`, схема `XrayVPN`, Run.

Из терминала (нужен полноценный Xcode, не только CLT):

```bash
xcodebuild -project XrayVPN.xcodeproj -scheme XrayVPN -configuration Release build
```

В проекте:

- `MACOSX_DEPLOYMENT_TARGET = 10.13`;
- `ARCHS = x86_64`;
- `CODE_SIGNING_ALLOWED = NO` (подпись делает shell-фаза в конце);
- shell-фаза `Copy xray and sign` копирует `Resources/xray` в бандл и
  подписывает его ad-hoc.

Если Xcode 9.4 ругается на отсутствие команды подписи — проверьте, что
`Resources/xray` уже скачан: фаза специально падает с понятным сообщением.

---

## 4. Запуск на 10.13 и Gatekeeper

Приложение не подписано Developer ID и не нотаризовано. Это нормально для
10.13, но Gatekeeper будет сопротивляться:

1. Снять quarantine:

   ```bash
   xattr -cr /Applications/XrayVPN.app
   ```

2. Правый клик по `XrayVPN.app` → **Открыть** → **Открыть**.
3. Если система пишет «приложение повреждено», проверьте:

   ```bash
   codesign --verify --deep --strict --verbose=2 /Applications/XrayVPN.app
   ```

   Для ad-hoc подписи достаточно `codesign -dv` без ошибок. Сообщение
   «damaged» чаще всего означает, что quarantine остался на вложенном `xray`
   или бандл переносили через архиватор, потерявший права.

`sudo spctl --master-disable` делать **не надо**: он отключает Gatekeeper
глобально.

---

## 5. Как это работает

1. Пользователь вводит URL подписки → `SubscriptionManager` делает
   `NSURLSession`-запрос (timeout 30/60 с, `User-Agent: XrayVPN/1.0`).
2. Ответ трактуется как Base64-список ссылок; поддерживаются Base64 URL-safe,
   без padding, с переводами строк, а также plain-text.
3. Каждая ссылка разбирается вручную (не через `NSURL`, чтобы не зависеть от
   капризов парсинга нестандартных схем): userinfo, host (включая IPv6 в
   скобках), port, query, fragment.
4. `XrayConfigBuilder` собирает JSON: SOCKS-inbound на `127.0.0.1:10808`,
   outbound под выбранный протокол, private CIDR → `direct`.
5. `XrayProcessController` пишет `config.json` (права `0600`) и запускает
   `xray run -c config.json`.
6. После запуска контроллер **проверяет TCP-подключением**, что порт 10808
   начал принимать соединения (до 15 секунд). Только после этого включается
   системный прокси.
7. `SystemProxyManager` перечисляет активные сервисы через
   `networksetup -listallnetworkservices`, сохраняет снимок
   `-getsocksfirewallproxy`, затем одним пакетом выполняет
   `-setsocksfirewallproxy` + `-setsocksfirewallproxystate on`.
8. При отключении порядок обратный: сначала вернуть прокси, потом остановить
   Xray (иначе на несколько секунд весь трафик уходит в мёртвый порт).
9. При выходе приложения — то же самое, синхронно, с ожиданием завершения.

---

## 6. Шаблоны config.json

Полные файлы — в `examples/`.

### VLESS + WebSocket + TLS

```json
{
  "inbounds": [{
    "listen": "127.0.0.1",
    "port": 10808,
    "protocol": "socks",
    "settings": { "auth": "noauth", "udp": true }
  }],
  "outbounds": [{
    "protocol": "vless",
    "settings": {
      "vnext": [{
        "address": "vless.example.com",
        "port": 443,
        "users": [{ "id": "UUID", "encryption": "none" }]
      }]
    },
    "streamSettings": {
      "network": "ws",
      "security": "tls",
      "tlsSettings": {
        "serverName": "vless.example.com",
        "allowInsecure": false,
        "fingerprint": "chrome"
      },
      "wsSettings": {
        "path": "/ray",
        "headers": { "Host": "vless.example.com" }
      }
    }
  }]
}
```

### VMess + TCP

```json
{
  "outbounds": [{
    "protocol": "vmess",
    "settings": {
      "vnext": [{
        "address": "vmess.example.com",
        "port": 443,
        "users": [{
          "id": "UUID",
          "alterId": 0,
          "security": "auto"
        }]
      }]
    },
    "streamSettings": {
      "network": "tcp",
      "security": "none",
      "tcpSettings": { "header": { "type": "none" } }
    }
  }]
}
```

В `examples/` те же конфиги лежат целиком, с `log`, `routing` и private CIDR.
Они проверены `python -m json.tool`; синтаксически валидны.

---

## 7. Reality и версии Xray-core: важный нюанс

В задании сказано: «Reality требует Xray ≥ 1.8, а он требует macOS ≥ 10.15».
Это не совсем так, и лучше знать точную картину.

Xray-core — Go-бинарник. Минимальная версия macOS определяется **тулчейном Go**,
которым собран релиз, а не номером Xray:

- Go 1.17–1.20 поддерживают macOS 10.13;
- Go 1.21+ требует macOS 10.15+;
- Go 1.20 — последний тулчейн с поддержкой 10.13.

Официальный release-workflow Xray:

| Релиз | Go в workflow | Может ли работать на 10.13 |
|---|---|---|
| v1.7.5 | 1.20 | да (рекомендуемый вариант) |
| v1.8.0 | 1.20 | вероятно да |
| v1.8.3 | 1.20 | вероятно да |
| v1.8.4 | 1.21 | нет, требует 10.15+ |

Ссылки:

- [Go: Minimum Requirements](https://go.googlesource.com/wiki/+/2c4983c48299d913e6cce3c60061eb38815b7f89/MinimumRequirements.md)
- [Go on Darwin](https://tip.golang.org/wiki/Darwin)
- [Xray v1.7.5 release.yml](https://github.com/XTLS/Xray-core/blob/v1.7.5/.github/workflows/release.yml)
- [Xray v1.8.3 release.yml](https://github.com/XTLS/Xray-core/blob/v1.8.3/.github/workflows/release.yml)
- [Xray v1.8.4 release.yml](https://github.com/XTLS/Xray-core/blob/v1.8.4/.github/workflows/release.yml)
- [Xray docs: Download and Install](https://xtls.github.io/document/install.html) — «смотрите release notes Go, соответствующие времени релиза».

Практический вывод: **Reality теоретически может работать на 10.13 с
Xray 1.8.0–1.8.3**, если бинарник действительно собран Go 1.20. Но:

- это не гарантируется и не тестировалось авторами Xray под 10.13;
- в этой сборке Reality **намеренно заблокирован** (требование задания);
- код не парсит `pbk`/`sid`/`spx` из ссылки, поэтому «просто снять проверку»
  недостаточно — нужна доработка `Server` + `XrayConfigBuilder`.

Если всё же нужно: возьмите `XRAY_VERSION=1.8.3 bash scripts/fetch-xray.sh`,
проверьте `otool -l Resources/xray | grep -A3 LC_BUILD_VERSION`, добавьте поля
Reality в модель и `realitySettings` в streamSettings. На 10.13 это останется
экспериментом.

Для штатной работы берите **v1.7.5**: он поддерживает VLESS Vision, Trojan,
WebSocket, gRPC, TLS и uTLS-fingerprint, а по минимальной ОС должен быть
совместим с 10.13.

---

## 8. Подводные камни именно 10.13

### 8.1. AppKit/Foundation API

Нельзя использовать:

- SwiftUI (10.15+);
- `NSFont.monospacedSystemFontOfSize:weight:` (10.15+) — используется Menlo;
- `NSColor.systemGreenColor` и компанию (10.14+) — используются калиброванные
  цвета;
- `NSApplication` scene-API, `NSWindow` tabbing (10.12+) — не нужны;
- `Network.framework` (10.14+) — только BSD-сокеты и `NSURLSession`;
- `NSFileManager` modern URL-API, появившиеся после 10.13.

Специально оставлено:

- `NSTask.launchPath` вместо `executableURL` (последний появился только в
  10.13, но `launchPath` надёжнее на старых SDK; warning подавлен);
- программная вёрстка вместо Auto Layout — меньше сюрпризов при сборке
  Xcode 9.4;
- `NSTableView` cell-based (`objectValueForTableColumn:`), а не view-based;
- никаких `@available`-веток: всё и так под 10.13.

### 8.2. Xray-бинарник

- Официальные релизы — это Go-бинарники без внешних `.dylib`, но с
  требованием к минимальной ОС от тулчейна. Проверяйте:

  ```bash
  otool -l Resources/xray | grep -A3 LC_BUILD_VERSION
  # minos 10.13 — ок; minos 10.15 — не запустится
  ```

- Если при запуске `dyld: Symbol not found` или `Killed: 9` — сначала
  `xattr -cr`, потом проверьте версию Xray/минимум ОС.
- Не берите `Xray-macos-arm64.zip`: на 10.13 x86_64.
- `geoip.dat`/`geosite.dat` не нужны: конфиг не использует `geoip:`/`geosite:`.
  Если добавите такие правила — базы должны лежать рядом с `xray`
  (`XRAY_LOCATION_ASSET` уже выставлен).

### 8.3. networksetup и права

- Изменение прокси через `networksetup` на 10.13 обычно требует root.
  Приложение сначала пробует команду без прав; если вывод похож на
  «must be root»/«administrator», **вся пачка команд** повторяется одним
  вызовом `osascript` с `with administrator privileges`. Так пользователь
  видит один запрос пароля, а не по одному на каждый сервис.
- `SMJobBless` (правильный privileged helper) требует подписи и team ID,
  поэтому для неподписанного приложения не подходит.
  `AuthorizationExecuteWithPrivileges` работает, но deprecated; в этой
  сборке не используется.
- `networksetup` не умеет «частично» применить пакет: если одна команда
  упала, снимок настроек остаётся, и следующий запуск предложит сброс.
- Служебные имена сервисов локализованы (`Wi-Fi`, `Ethernet`, `USB 10/100/1000 LAN`),
  поэтому они не хардкодятся, а перечисляются через `-listallnetworkservices`.
- Если пользователь отменил ввод пароля, приложение не падает: статус
  `error`, прокси-снимок остаётся, есть меню «Прокси → Сбросить системный прокси».

### 8.4. Системный SOCKS — это не VPN

- macOS SOCKS-прокси проксирует **TCP**. UDP/QUIC (в том числе часть
  YouTube/Google) пойдёт напрямую или отвалится; браузеры обычно
  откатываются на TCP, но не все приложения.
- DNS-запросы системным прокси не проксируются: приложение резолвит имена
  через системный resolver. Это не полноценная защита от DNS-утечек.
- Не все программы читают системные настройки прокси (Firefox по умолчанию
  нет, некоторые Electron-приложения — тоже). Для них нужен ручной SOCKS
  `127.0.0.1:10808`.
- Нет kill switch: если Xray умер, трафик может пойти напрямую, пока прокси
  не выключен. Поэтому при аварийном завершении приложение старается
  восстановить настройки и предупреждает.

### 8.5. Сеть, TLS и подписки

- 10.13 умеет TLS 1.2 (Secure Transport), но не TLS 1.3. Сервер подписки,
  который отдаёт контент только по TLS 1.3, не заработает через
  `NSURLSession`; обход — качать подписку `curl`/`wget` и вставлять список
  вручную (в текущей версии UI такого импорта нет).
- ATS ослаблен (`NSAllowsArbitraryLoads = true`), иначе `http://`-подписки
  не работают. Это осознанный компромисс; токен подписки по HTTP виден
  провайдеру и любому посреднику.
- Провайдеры отдают подписку по-разному: Base64 с переносами, URL-safe
  Base64 без `=`, plain text, `vmess://` с JSON внутри Base64. Парсер
  старается покрыть все варианты, но экзотика (Clash YAML, `ss://`,
  `hysteria://`) игнорируется.
- Для VLESS+Reality в ссылке есть `pbk`, `sid`, `spx`, `fp`; эта сборка
  видит `security=reality` и честно отказывается подключаться.

### 8.6. Gatekeeper, подпись, quarantine

- Приложение ad-hoc: `codesign --force --deep --sign -`. Этого достаточно
  для запуска на 10.13, но не для нотаризации.
- `--deep` подписывает и вложенный `xray`. Если подписать только `.app`,
  вложенный бинарник останется неподписанным, и `codesign --verify --deep`
  будет ругаться.
- После скачивания/распаковки:

  ```bash
  xattr -cr XrayVPN.app
  ```

  иначе возможен «App is damaged» или запуск из read-only App Translocation.
- Не ставьте приложение в `~/Downloads` на постоянку: запуск из карантинной
  папки может привести к translocation и странным правам. Лучше
  `/Applications`.

### 8.7. Процессы, порт, завершение

- Порт 10808 может быть занят другим клиентом (v2rayU, Shadowrocket и т.п.).
  Контроллер проверяет порт **до** запуска и отдаёт понятную ошибку, а не
  «connected» с чужим прокси.
- «Зависший» xray после падения приложения: `lsof -nP -iTCP:10808 -sTCP:LISTEN`
  и `kill`. Приложение не убивает чужие процессы.
- При выходе используется `applicationShouldTerminate` + `NSTerminateLater`:
  сначала SIGTERM (до 3 с), затем SIGKILL, потом восстановление прокси.
  Если пользователь отменит запрос пароля, приложение всё равно выйдет,
  а снимок останется для следующего запуска.
- `NSSupportsSuddenTermination = false` — иначе система могла бы убить
  приложение без cleanup.

### 8.8. Xcode и сборка

- Xcode 9.4 — последний, который ставится на 10.13. Проект сделан с
  `objectVersion = 46`, `compatibilityVersion = "Xcode 3.2"`, чтобы открываться
  и в 9.4, и в новых Xcode.
- `CODE_SIGNING_ALLOWED = NO` + финальная shell-фаза с ad-hoc подписью —
  меньше конфликтов с «No signing certificate».
- `build.sh` не требует Xcode, только Command Line Tools; `xcrun` может
  отсутствовать — скрипт это переживает.
- `bash 3.2` на 10.13: в скрипте используется совместимое раскрытие пустого
  массива, никаких `mapfile`/ассоциативных массивов.

### 8.9. Хранение секретов

- `config.json` содержит UUID/пароль и лежит в
  `~/Library/Application Support/XrayVPN/config.json` с правами `0600`.
- URL подписки (в котором часто есть токен) хранится в `NSUserDefaults`
  открытым текстом. Для домашнего клиента это приемлемо; для параноидального
  режима надо переносить в Keychain.
- Лог Xray не содержит UUID, но может содержать адреса серверов.

---

## 9. Диагностика

| Симптом | Что проверить |
|---|---|
| «Xray не запустился», код 1 | `build/XrayVPN.app/Contents/Resources/xray -version`; `otool -l ... | grep minos`; `xattr -l` |
| `dyld: Symbol not found` | версия Xray собрана Go 1.21+; взять v1.7.5 |
| `Killed: 9` | quarantine/подпись: `xattr -cr`, `codesign --verify --deep` |
| Порт 10808 занят | `lsof -nP -iTCP:10808 -sTCP:LISTEN` |
| Прокси включён, интернета нет | `scutil --proxy`; `bash scripts/reset-proxy.sh` |
| «Отменено: нет прав администратора» | ввести пароль администратора; проверить, что пользователь в группе admin |
| Подписка: HTTP 403/404 | токен истёк; открыть URL в браузере |
| Подписка: «HTML вместо подписки» | провайдер отдал страницу ошибки/капчу |
| Сервер серый в таблице | `unsupportedReason`: Reality, h2/quic, неверный flow/encryption |
| После quit прокси остался | снимок сохранился; при следующем запуске появится предупреждение или `reset-proxy.sh` |
| Приложение не появляется в Dock | проверить `NSPrincipalClass`/`CFBundleExecutable` в Info.plist |

Быстрая проверка конфига без приложения:

```bash
./Resources/xray run -c examples/config-vless-ws-tls.json
```

(подставьте реальные данные; процесс будет слушать 10808, остановите Ctrl+C).

---

## 10. Чек-лист проверки на 10.13

1. `sw_vers` → 10.13.6, `uname -m` → x86_64.
2. `bash scripts/fetch-xray.sh` → `xray -version` печатает версию.
3. `bash build.sh` → `codesign --verify --deep --strict` без ошибок.
4. Запуск через «Правый клик → Открыть», окно появилось.
5. Подписка с `vless://` + ws + tls: серверы видны, выбор работает.
6. Подключение: в логе `Xray ... started`, статус `Подключено`.
7. `scutil --proxy` → `SOCKSEnable : 1`, `SOCKSProxy : 127.0.0.1`, `SOCKSPort : 10808`.
8. Safari открывает `https://ifconfig.me` и показывает IP сервера.
9. Отключение: `scutil --proxy` → `SOCKSEnable : 0`, прокси прежний (если был).
10. Повторное подключение/отключение 3–5 раз — нет «port busy».
11. Quit при подключённом VPN → прокси выключен, `xray` не висит.
12. Force quit (`kill -9`) → при следующем запуске предложение сбросить прокси.
13. VMess+TCP и Trojan+gRPC — по возможности.
14. Сервер с `security=reality` → понятное сообщение, а не молчаливый отказ.

---

## 11. Лицензия и сторонний код

Код приложения — ваш; делайте с ним что хотите.
Xray-core распространяется по MPL-2.0. При распространении бандла с `xray`
приложите `LICENSE` Xray (скрипт `fetch-xray.sh` копирует его в
`Resources/LICENSE.xray`, `build.sh` кладёт в бандл). Исходники Xray —
<https://github.com/XTLS/Xray-core>.

---

## 12. Что можно улучшить дальше

- Keychain для URL подписки и UUID.
- Импорт списка из файла/буфера обмена (для TLS 1.3-провайдеров).
- Ping/тест задержки через SOCKS.
- Поддержка `h2`/`quic` (Xray 1.7 умеет, но на 10.13 не тестировалось).
- Отдельный privileged helper вместо `osascript` (потребует подписи).
- Автозапуск через `SMAppService` недоступен на 10.13; только
  `LaunchAgent`/`loginItem`.
