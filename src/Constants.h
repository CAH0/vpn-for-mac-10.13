//
//  Constants.h
//  XrayVPN
//
//  Общие константы. Никаких сторонних зависимостей — только Foundation/AppKit.
//  Целевая ОС: macOS 10.13 (High Sierra), x86_64.
//

#import <Foundation/Foundation.h>

// Имя приложения. Используется и как имя папки в Application Support.
#define VPN_APP_NAME                        @"XrayVPN"
#define VPN_BUNDLE_ID                       @"com.example.xrayvpn"
#define VPN_APP_VERSION                     @"1.0.0"

// Локальный SOCKS5-вход Xray. Наружу ничего не слушает.
#define VPN_SOCKS_HOST                      @"127.0.0.1"
#define VPN_SOCKS_PORT                      10808

// Файлы в ~/Library/Application Support/XrayVPN/
#define VPN_CONFIG_FILE_NAME                @"config.json"
#define VPN_SUBSCRIPTION_CACHE_FILE_NAME    @"subscription.txt"

// Домен ошибок приложения.
#define VPN_ERROR_DOMAIN                    @"com.example.xrayvpn.error"

// Ключи NSUserDefaults.
#define VPN_DEFAULTS_SUBSCRIPTION_URL       @"SubscriptionURL"
#define VPN_DEFAULTS_SELECTED_SERVER        @"SelectedServerIndex"
#define VPN_DEFAULTS_PROXY_SNAPSHOT         @"ProxySnapshot"
#define VPN_DEFAULTS_SHOWN_STALE_WARNING    @"ShownStaleProxyWarning"
