//
//  Utils.h
//  XrayVPN
//
//  Небольшие утилиты: разбор Base64/URL, работа с файловой системой,
//  проверка локального TCP-порта. Всё собрано на Foundation и POSIX,
//  поэтому одинаково работает на 10.13.
//

#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

// Обрезает пробелы и переводы строк. nil превращает в пустую строку.
FOUNDATION_EXPORT NSString *VPNTrim(NSString *_Nullable value);

// Декодирует Base64 (в том числе URL-safe и без padding).
// Возвращает nil, если декодировать не удалось.
FOUNDATION_EXPORT NSString *_Nullable VPNBase64Decode(NSString *_Nullable value);

// Percent-decoding. plusAsSpace == YES трактует '+' как пробел
// (так принято в query-строках, но не в пути URL).
FOUNDATION_EXPORT NSString *VPNPercentDecode(NSString *_Nullable value, BOOL plusAsSpace);

// Разбирает "a=1&b=2" в словарь. Ключи приводятся к нижнему регистру,
// значения percent-decoded.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *VPNParseQuery(NSString *_Nullable query);

// ~/Library/Application Support/XrayVPN
FOUNDATION_EXPORT NSString *VPNAppSupportDirectory(void);

// Создаёт каталог (0700), если его нет. YES — каталог существует и доступен.
FOUNDATION_EXPORT BOOL VPNEnsureDirectory(NSString *path, NSError *_Nullable *_Nullable error);

// Быстрая проверка: слушает ли кто-то TCP-порт на 127.0.0.1.
// Нужна, чтобы (а) не стартовать Xray на занятом порту и
// (б) дождаться готовности SOCKS-входа.
FOUNDATION_EXPORT BOOL VPNCanConnectIPv4(NSString *host, uint16_t port, NSTimeInterval timeout);

// Короткий конструктор NSError с русским описанием.
FOUNDATION_EXPORT NSError *VPNMakeError(NSInteger code, NSString *format, ...)
    NS_FORMAT_FUNCTION(2, 3);

NS_ASSUME_NONNULL_END
