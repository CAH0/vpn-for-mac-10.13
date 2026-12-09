//
//  Server.m
//  XrayVPN
//

#import "Server.h"

@implementation Server

- (instancetype)init
{
    self = [super init];
    if (self) {
        _port = 443;
        _alterId = 0;
        _network = @"tcp";
        _security = @"none";
        _vlessEncryption = @"none";
        _vmessSecurity = @"auto";
        _tcpHeaderType = @"none";
        _flow = @"";
        _sni = @"";
        _wsPath = @"/";
        _wsHost = @"";
        _grpcServiceName = @"";
        _fingerprint = @"";
        _alpn = @"";
        _rawLink = @"";
    }
    return self;
}

- (NSString *)protocolLabel
{
    switch (self.protocol) {
        case ServerProtocolVLESS:  return @"VLESS";
        case ServerProtocolVMess:  return @"VMess";
        case ServerProtocolTrojan: return @"Trojan";
    }
    return @"?";
}

- (NSString *)displayName
{
    if (self.name.length > 0) {
        return self.name;
    }

    NSString *host = self.host;
    if ([host containsString:@":"]) {
        host = [NSString stringWithFormat:@"[%@]", host];
    }
    return [NSString stringWithFormat:@"%@:%ld", host, (long)self.port];
}

- (NSString *)unsupportedReason
{
    if (self.explicitUnsupportedReason.length > 0) {
        return self.explicitUnsupportedReason;
    }

    if (self.host.length == 0) {
        return @"в ссылке не указан адрес сервера";
    }
    if (self.port <= 0 || self.port > 65535) {
        return @"некорректный порт";
    }
    if (self.userId.length == 0) {
        return (self.protocol == ServerProtocolTrojan)
            ? @"в ссылке нет пароля Trojan"
            : @"в ссылке нет UUID";
    }

    NSString *network = [self.network lowercaseString];
    if (![network isEqualToString:@"tcp"] &&
        ![network isEqualToString:@"ws"] &&
        ![network isEqualToString:@"grpc"]) {
        return [NSString stringWithFormat:
                @"транспорт «%@» не поддерживается этой сборкой (разрешены tcp / ws / grpc)",
                self.network];
    }

    NSString *security = [self.security lowercaseString];
    if ([security isEqualToString:@"reality"]) {
        // Осознанное ограничение сборки. Технически Xray 1.8.0–1.8.3 собран
        // Go 1.20 и может работать на 10.13, но это не гарантируется;
        // см. README, раздел «Reality».
        return @"Reality не поддерживается этой сборкой (нужен Xray ≥ 1.8; "
               @"на 10.13 надёжность не гарантируется)";
    }
    if ([security isEqualToString:@"xtls"]) {
        return @"устаревший транспорт xtls не поддерживается";
    }
    if (![security isEqualToString:@"none"] && ![security isEqualToString:@"tls"]) {
        return [NSString stringWithFormat:@"неизвестный тип безопасности «%@»", self.security];
    }

    if (self.protocol == ServerProtocolVLESS) {
        if (![self.vlessEncryption.lowercaseString isEqualToString:@"none"]) {
            return [NSString stringWithFormat:
                    @"VLESS encryption=«%@» не поддерживается (нужно none)",
                    self.vlessEncryption];
        }
        if (self.flow.length > 0) {
            if (![self.flow isEqualToString:@"xtls-rprx-vision"]) {
                return [NSString stringWithFormat:@"VLESS flow «%@» не поддерживается", self.flow];
            }
            if (![network isEqualToString:@"tcp"] || ![security isEqualToString:@"tls"]) {
                return @"flow xtls-rprx-vision требует транспорт tcp и TLS";
            }
        }
    }

    // TCP-маскировка (header.type=http/srtp и т.п.) не поддерживается ни для
    // одного протокола: конфиг всегда ставит header.type=none.
    if (self.tcpHeaderType.length > 0 &&
        ![self.tcpHeaderType.lowercaseString isEqualToString:@"none"]) {
        return [NSString stringWithFormat:
                @"маскировка TCP header «%@» не поддерживается",
                self.tcpHeaderType];
    }

    if (self.protocol == ServerProtocolVMess) {
        NSSet *allowed = [NSSet setWithObjects:@"auto", @"aes-128-gcm",
                          @"chacha20-poly1305", @"none", @"zero", nil];
        if (![allowed containsObject:self.vmessSecurity.lowercaseString]) {
            return [NSString stringWithFormat:
                    @"VMess security «%@» не поддерживается", self.vmessSecurity];
        }
    }

    if (self.protocol == ServerProtocolTrojan &&
        ![security isEqualToString:@"tls"]) {
        return @"Trojan без TLS не поддерживается (в ссылке нет security=tls)";
    }

    return nil;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@ %@ %@:%ld %@/%@>",
            NSStringFromClass([self class]), [self protocolLabel],
            self.host, (long)self.port, self.network, self.security];
}

@end
