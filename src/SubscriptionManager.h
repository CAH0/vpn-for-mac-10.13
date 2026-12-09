//
//  SubscriptionManager.h
//  XrayVPN
//
//  Загрузка subscription URL и разбор Base64-списка ссылок.
//  Поддерживаются vless://, vmess://, trojan://.
//

#import <Foundation/Foundation.h>
#import "Server.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^SubscriptionCompletion)(NSArray<Server *> *_Nullable servers,
                                       NSError *_Nullable error);

@interface SubscriptionManager : NSObject

// Асинхронная загрузка. completion всегда вызывается в главном потоке.
- (void)loadSubscriptionFromURLString:(NSString *)urlString
                           completion:(SubscriptionCompletion)completion;

// Разбор уже полученного тела подписки (Base64 или plain-text).
+ (nullable NSArray<Server *> *)serversFromBody:(NSString *)body
                                          error:(NSError *_Nullable *_Nullable)error;

// Разбор одной ссылки. nil — ссылка не поддерживается/битая.
+ (nullable Server *)serverFromLink:(NSString *)link;

// Кэш последней удачной подписки, чтобы список не пропадал после перезапуска.
+ (nullable NSString *)cachedBody;
+ (void)cacheBody:(NSString *)body;

@end

NS_ASSUME_NONNULL_END
