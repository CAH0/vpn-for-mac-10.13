//
//  SystemProxyManager.h
//  XrayVPN
//
//  Управление системным SOCKS-прокси через /usr/sbin/networksetup.
//  SCNetworkConfiguration на 10.13 действительно ведёт себя нестабильно,
//  поэтому сознательно используем networksetup + osascript для elevation.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SystemProxyManager : NSObject

// Включает SOCKS 127.0.0.1:10808 на всех активных сетевых сервисах.
// Перед изменением сохраняет снимок прежних настроек в NSUserDefaults.
- (BOOL)enableSOCKSProxyOnAllServices:(NSError *_Nullable *_Nullable)error;

// Возвращает прокси к состоянию из снимка. Если снимка нет — просто выключает.
- (BOOL)disableSOCKSProxyRestoringPrevious:(NSError *_Nullable *_Nullable)error;

// Аварийный сброс: выключает SOCKS-прокси на всех сервисах и удаляет снимок.
- (BOOL)resetSOCKSProxyToOff:(NSError *_Nullable *_Nullable)error;

// YES — в прошлый раз приложение не смогло восстановить настройки
// (крэш/force quit). При старте стоит предложить сброс.
- (BOOL)hasStaleConfiguration;

+ (NSArray<NSString *> *)currentNetworkServices;

@end

NS_ASSUME_NONNULL_END
