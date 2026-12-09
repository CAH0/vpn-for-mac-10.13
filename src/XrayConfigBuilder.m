//
//  XrayConfigBuilder.m
//  XrayVPN
//

#import "XrayConfigBuilder.h"
#import "Constants.h"
#import "Utils.h"

@interface XrayConfigBuilder ()
+ (NSArray<NSString *> *)privateNetworks;
+ (nullable NSDictionary<NSString *, id> *)streamSettingsForServer:(Server *)server
                                                             error:(NSError **)error;
+ (nullable NSDictionary<NSString *, id> *)outboundForServer:(Server *)server
                                                       error:(NSError **)error;
@end

@implementation XrayConfigBuilder

+ (NSArray<NSString *> *)privateNetworks
{
    // Никакого geoip:private — он требует geoip.dat рядом с бинарником.
    // Явные CIDR работают всегда и не тянут за собой базы GeoIP.
    return @[
        @"127.0.0.0/8",
        @"10.0.0.0/8",
        @"172.16.0.0/12",
        @"192.168.0.0/16",
        @"169.254.0.0/16",
        @"224.0.0.0/4",
        @"255.255.255.255/32",
        @"::1/128",
        @"fc00::/7",
        @"fe80::/10"
    ];
}

+ (NSDictionary<NSString *, id> *)streamSettingsForServer:(Server *)server
                                                    error:(NSError **)error
{
    NSString *network = server.network.lowercaseString;
    NSString *security = server.security.lowercaseString;

    NSMutableDictionary<NSString *, id> *stream = [NSMutableDictionary dictionary];
    stream[@"network"] = network;
    stream[@"security"] = security;

    if ([security isEqualToString:@"tls"]) {
        NSString *serverName = server.sni.length > 0 ? server.sni : server.host;
        NSMutableDictionary<NSString *, id> *tls = [NSMutableDictionary dictionary];
        tls[@"serverName"] = serverName;
        tls[@"allowInsecure"] = @NO;

        if (server.fingerprint.length > 0) {
            NSSet *knownFingerprints = [NSSet setWithObjects:
                @"chrome", @"firefox", @"safari", @"ios", @"android",
                @"edge", @"360", @"qq", @"random", @"randomized", nil];
            NSString *fingerprint = server.fingerprint.lowercaseString;
            if (![knownFingerprints containsObject:fingerprint]) {
                if (error) {
                    *error = VPNMakeError(300,
                        @"Неизвестный TLS fingerprint «%@». "
                        @"Поддерживаются: chrome, firefox, safari, ios, android, edge, 360, qq, random, randomized.",
                        server.fingerprint);
                }
                return nil;
            }
            tls[@"fingerprint"] = fingerprint;
        }

        if (server.alpn.length > 0) {
            NSMutableArray<NSString *> *alpn = [NSMutableArray array];
            for (NSString *item in [server.alpn componentsSeparatedByString:@","]) {
                NSString *trimmed = VPNTrim(item);
                if (trimmed.length > 0) {
                    [alpn addObject:trimmed];
                }
            }
            if (alpn.count > 0) {
                tls[@"alpn"] = alpn;
            }
        }

        stream[@"tlsSettings"] = tls;
    }

    if ([network isEqualToString:@"ws"]) {
        NSMutableDictionary<NSString *, id> *ws = [NSMutableDictionary dictionary];
        NSString *path = server.wsPath.length > 0 ? server.wsPath : @"/";
        if (![path hasPrefix:@"/"]) {
            path = [@"/" stringByAppendingString:path];
        }
        ws[@"path"] = path;

        NSString *hostHeader = server.wsHost;
        if (hostHeader.length == 0) {
            hostHeader = server.sni.length > 0 ? server.sni : server.host;
        }
        if (hostHeader.length > 0) {
            ws[@"headers"] = @{ @"Host" : hostHeader };
        }
        stream[@"wsSettings"] = ws;
    } else if ([network isEqualToString:@"grpc"]) {
        stream[@"grpcSettings"] = @{ @"serviceName" : server.grpcServiceName ?: @"" };
    } else if ([network isEqualToString:@"tcp"]) {
        stream[@"tcpSettings"] = @{ @"header" : @{ @"type" : @"none" } };
    }

    return stream;
}

+ (NSDictionary<NSString *, id> *)outboundForServer:(Server *)server
                                               error:(NSError **)error
{
    NSDictionary<NSString *, id> *stream = [self streamSettingsForServer:server error:error];
    if (stream == nil) {
        return nil;
    }

    NSMutableDictionary<NSString *, id> *outbound = [NSMutableDictionary dictionary];
    outbound[@"tag"] = @"proxy";
    outbound[@"streamSettings"] = stream;

    if (server.protocol == ServerProtocolVLESS) {
        NSMutableDictionary<NSString *, id> *user = [NSMutableDictionary dictionary];
        user[@"id"] = server.userId;
        user[@"encryption"] = @"none";
        if (server.flow.length > 0) {
            user[@"flow"] = server.flow;
        }

        outbound[@"protocol"] = @"vless";
        outbound[@"settings"] = @{
            @"vnext" : @[
                @{
                    @"address" : server.host,
                    @"port" : @(server.port),
                    @"users" : @[ user ]
                }
            ]
        };
    } else if (server.protocol == ServerProtocolVMess) {
        outbound[@"protocol"] = @"vmess";
        outbound[@"settings"] = @{
            @"vnext" : @[
                @{
                    @"address" : server.host,
                    @"port" : @(server.port),
                    @"users" : @[
                        @{
                            @"id" : server.userId,
                            @"alterId" : @(server.alterId),
                            @"security" : server.vmessSecurity ?: @"auto"
                        }
                    ]
                }
            ]
        };
    } else if (server.protocol == ServerProtocolTrojan) {
        outbound[@"protocol"] = @"trojan";
        outbound[@"settings"] = @{
            @"servers" : @[
                @{
                    @"address" : server.host,
                    @"port" : @(server.port),
                    @"password" : server.userId
                }
            ]
        };
    } else {
        if (error) {
            *error = VPNMakeError(301, @"Неизвестный протокол сервера.");
        }
        return nil;
    }

    return outbound;
}

+ (NSDictionary<NSString *, id> *)configForServer:(Server *)server
                                            error:(NSError **)error
{
    if (server == nil) {
        if (error) {
            *error = VPNMakeError(302, @"Сервер не выбран.");
        }
        return nil;
    }

    NSString *unsupported = [server unsupportedReason];
    if (unsupported.length > 0) {
        if (error) {
            *error = VPNMakeError(303, @"Сервер не поддерживается: %@.", unsupported);
        }
        return nil;
    }

    NSDictionary<NSString *, id> *proxyOutbound = [self outboundForServer:server error:error];
    if (proxyOutbound == nil) {
        return nil;
    }

    NSDictionary<NSString *, id> *inbound = @{
        @"tag" : @"socks-in",
        @"listen" : VPN_SOCKS_HOST,
        @"port" : @(VPN_SOCKS_PORT),
        @"protocol" : @"socks",
        @"settings" : @{
            @"auth" : @"noauth",
            @"udp" : @YES,
            @"userLevel" : @0
        },
        @"sniffing" : @{
            @"enabled" : @YES,
            @"destOverride" : @[ @"http", @"tls" ]
        }
    };

    NSDictionary<NSString *, id> *direct = @{
        @"tag" : @"direct",
        @"protocol" : @"freedom",
        @"settings" : @{}
    };

    NSDictionary<NSString *, id> *block = @{
        @"tag" : @"block",
        @"protocol" : @"blackhole",
        @"settings" : @{}
    };

    NSDictionary<NSString *, id> *routing = @{
        // AsIs: не резолвим домены ради правил — меньше задержек и утечек DNS.
        @"domainStrategy" : @"AsIs",
        @"rules" : @[
            @{
                @"type" : @"field",
                @"ip" : [self privateNetworks],
                @"outboundTag" : @"direct"
            }
        ]
    };

    return @{
        @"log" : @{
            @"loglevel" : @"info",
            @"access" : @"none",
            @"error" : @""
        },
        @"inbounds" : @[ inbound ],
        @"outbounds" : @[ proxyOutbound, direct, block ],
        @"routing" : routing
    };
}

+ (NSData *)JSONDataForServer:(Server *)server error:(NSError **)error
{
    NSDictionary *config = [self configForServer:server error:error];
    if (config == nil) {
        return nil;
    }

    NSError *jsonError = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:config
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:&jsonError];
    if (data == nil) {
        if (error) {
            *error = VPNMakeError(304,
                @"Не удалось сериализовать config.json: %@",
                jsonError.localizedDescription ?: @"неизвестная ошибка");
        }
        return nil;
    }

    NSMutableData *result = [NSMutableData dataWithData:data];
    [result appendBytes:"\n" length:1];
    return result;
}

@end
