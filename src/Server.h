//
//  Server.h
//  XrayVPN
//
//  Одна запись из подписки. Модель ничего не знает про UI и про Xray —
//  это просто разобранная ссылка vless:// / vmess:// / trojan://.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, ServerProtocol) {
    ServerProtocolVLESS = 0,
    ServerProtocolVMess,
    ServerProtocolTrojan
};

@interface Server : NSObject

@property (nonatomic, assign) ServerProtocol protocol;

// Отображаемое имя (фрагмент после # или ps из vmess-json).
@property (nonatomic, copy) NSString *name;

// Хост без квадратных скобок. Для IPv6 хранится в чистом виде.
@property (nonatomic, copy) NSString *host;
@property (nonatomic, assign) NSInteger port;

// VLESS/VMess: UUID. Trojan: пароль.
@property (nonatomic, copy) NSString *userId;

// VLESS: "none" (другие значения Xray не умеет).
@property (nonatomic, copy) NSString *vlessEncryption;
// VLESS: "" или "xtls-rprx-vision".
@property (nonatomic, copy) NSString *flow;

// VMess.
@property (nonatomic, assign) NSInteger alterId;
@property (nonatomic, copy) NSString *vmessSecurity;   // auto / aes-128-gcm / ...
@property (nonatomic, copy) NSString *tcpHeaderType;   // none — единственный поддерживаемый

// Транспорт: tcp / ws / grpc. Всё остальное считается неподдерживаемым.
@property (nonatomic, copy) NSString *network;

// Безопасность: none / tls. reality и xtls намеренно не поддерживаются.
@property (nonatomic, copy) NSString *security;

@property (nonatomic, copy) NSString *sni;
@property (nonatomic, copy) NSString *wsPath;
@property (nonatomic, copy) NSString *wsHost;          // заголовок Host для WebSocket
@property (nonatomic, copy) NSString *grpcServiceName;
@property (nonatomic, copy) NSString *fingerprint;     // uTLS: chrome / firefox / ...
@property (nonatomic, copy) NSString *alpn;            // "h2,http/1.1"

// Исходная ссылка — пригодится для отладки и дедупликации.
@property (nonatomic, copy) NSString *rawLink;

// Причина, по которой сервер нельзя использовать в этой сборке.
// Заполняется парсером для случаев, которые не выводятся из полей
// (например, encryption != none).
@property (nonatomic, copy, nullable) NSString *explicitUnsupportedReason;

- (NSString *)displayName;
- (NSString *)protocolLabel;

// nil — сервер можно подключать. Иначе — человекочитаемая причина.
- (nullable NSString *)unsupportedReason;

@end

NS_ASSUME_NONNULL_END
