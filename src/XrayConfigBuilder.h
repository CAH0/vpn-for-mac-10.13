//
//  XrayConfigBuilder.h
//  XrayVPN
//
//  Генерация config.json для Xray-core из выбранного Server.
//  Сознательно поддерживаются только tcp/ws/grpc + none/tls.
//

#import <Foundation/Foundation.h>
#import "Server.h"

NS_ASSUME_NONNULL_BEGIN

@interface XrayConfigBuilder : NSObject

// Готовый конфиг в виде словаря (удобно для отладки/тестов).
+ (nullable NSDictionary<NSString *, id> *)configForServer:(Server *)server
                                                     error:(NSError *_Nullable *_Nullable)error;

// Сразу JSON-данные, pretty-printed, с завершающим переводом строки.
+ (nullable NSData *)JSONDataForServer:(Server *)server
                                 error:(NSError *_Nullable *_Nullable)error;

@end

NS_ASSUME_NONNULL_END
