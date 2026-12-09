//
//  SubscriptionManager.m
//  XrayVPN
//

#import "SubscriptionManager.h"
#import "Constants.h"
#import "Utils.h"

// ---------------------------------------------------------------------------
// Разбор ссылок
// ---------------------------------------------------------------------------

static NSString *VPNStringValue(NSDictionary *dictionary, NSString *key)
{
    id value = dictionary[key];
    if ([value isKindOfClass:[NSString class]]) {
        return value;
    }
    if ([value isKindOfClass:[NSNumber class]]) {
        return [value stringValue];
    }
    return @"";
}

static NSInteger VPNIntegerValue(NSDictionary *dictionary, NSString *key, NSInteger fallback)
{
    id value = dictionary[key];
    if ([value isKindOfClass:[NSNumber class]]) {
        return [value integerValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *trimmed = VPNTrim(value);
        if (trimmed.length == 0) {
            return fallback;
        }
        return [trimmed integerValue];
    }
    return fallback;
}

static NSString *VPNAlpnValue(NSDictionary *dictionary)
{
    id value = dictionary[@"alpn"];
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *items = [NSMutableArray array];
        for (id item in (NSArray *)value) {
            if ([item isKindOfClass:[NSString class]] && [item length] > 0) {
                [items addObject:item];
            }
        }
        return [items componentsJoinedByString:@","];
    }
    if ([value isKindOfClass:[NSString class]]) {
        return value;
    }
    return @"";
}

// Разбирает "vless://user@host:port?query#fragment".
// Возвращает NO, если ссылка структурно битая.
static BOOL VPNParseLink(NSString *link,
                         NSString *__autoreleasing *outScheme,
                         NSString *__autoreleasing *outUserInfo,
                         NSString *__autoreleasing *outHost,
                         NSInteger *outPort,
                         NSDictionary<NSString *, NSString *> *__autoreleasing *outQuery,
                         NSString *__autoreleasing *outFragment)
{
    NSRange schemeRange = [link rangeOfString:@"://"];
    if (schemeRange.location == NSNotFound || schemeRange.location == 0) {
        return NO;
    }

    NSString *scheme = [[link substringToIndex:schemeRange.location] lowercaseString];
    NSString *rest = [link substringFromIndex:NSMaxRange(schemeRange)];

    NSString *fragment = @"";
    NSRange hash = [rest rangeOfString:@"#"];
    if (hash.location != NSNotFound) {
        fragment = [rest substringFromIndex:NSMaxRange(hash)];
        rest = [rest substringToIndex:hash.location];
    }

    NSString *queryString = @"";
    NSRange question = [rest rangeOfString:@"?"];
    if (question.location != NSNotFound) {
        queryString = [rest substringFromIndex:NSMaxRange(question)];
        rest = [rest substringToIndex:question.location];
    }

    // Пароль Trojan может содержать '@', поэтому отделяем по последнему '@'.
    NSRange at = [rest rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location == NSNotFound) {
        return NO;
    }
    NSString *userInfo = [rest substringToIndex:at.location];
    NSString *hostPort = [rest substringFromIndex:NSMaxRange(at)];

    if (userInfo.length == 0 || hostPort.length == 0) {
        return NO;
    }

    NSString *host = nil;
    NSString *portString = nil;

    if ([hostPort hasPrefix:@"["]) {
        NSRange close = [hostPort rangeOfString:@"]"];
        if (close.location == NSNotFound) {
            return NO;
        }
        host = [hostPort substringWithRange:NSMakeRange(1, close.location - 1)];
        NSString *tail = [hostPort substringFromIndex:NSMaxRange(close)];
        if (tail.length > 0) {
            if (![tail hasPrefix:@":"]) {
                return NO;
            }
            portString = [tail substringFromIndex:1];
        }
    } else {
        NSRange colon = [hostPort rangeOfString:@":" options:NSBackwardsSearch];
        if (colon.location == NSNotFound) {
            return NO;
        }
        host = [hostPort substringToIndex:colon.location];
        portString = [hostPort substringFromIndex:NSMaxRange(colon)];
    }

    host = VPNTrim(VPNPercentDecode(host, NO));
    portString = VPNTrim(portString);

    if (host.length == 0) {
        return NO;
    }

    NSInteger port = 443;
    if (portString.length > 0) {
        port = [portString integerValue];
    }
    if (port <= 0 || port > 65535) {
        return NO;
    }

    *outScheme = scheme;
    *outUserInfo = VPNPercentDecode(userInfo, NO);
    *outHost = host;
    *outPort = port;
    *outQuery = VPNParseQuery(queryString);
    *outFragment = VPNPercentDecode(fragment, NO);
    return YES;
}

static NSUInteger VPNCountOccurrences(NSString *haystack, NSString *needle)
{
    if (haystack.length == 0 || needle.length == 0) {
        return 0;
    }
    NSUInteger count = 0;
    NSRange searchRange = NSMakeRange(0, haystack.length);
    while (searchRange.length > 0) {
        NSRange found = [haystack rangeOfString:needle options:0 range:searchRange];
        if (found.location == NSNotFound) {
            break;
        }
        count++;
        NSUInteger next = NSMaxRange(found);
        searchRange = NSMakeRange(next, haystack.length - next);
    }
    return count;
}

static NSString *VPNStripBOM(NSString *text)
{
    if ([text hasPrefix:@"\uFEFF"]) {
        return [text substringFromIndex:1];
    }
    return text;
}

// ---------------------------------------------------------------------------

@interface SubscriptionManager ()
+ (nullable Server *)vmessServerFromLink:(NSString *)link;
@end

@implementation SubscriptionManager

+ (Server *)serverFromLink:(NSString *)link
{
    NSString *trimmed = VPNTrim(link);
    if (trimmed.length < 8 || ![trimmed containsString:@"://"]) {
        return nil;
    }

    NSString *scheme = [[trimmed substringToIndex:[trimmed rangeOfString:@"://"].location] lowercaseString];

    if ([scheme isEqualToString:@"vmess"]) {
        return [self vmessServerFromLink:trimmed];
    }
    if (![scheme isEqualToString:@"vless"] && ![scheme isEqualToString:@"trojan"]) {
        return nil;
    }

    NSString *parsedScheme = nil;
    NSString *userInfo = nil;
    NSString *host = nil;
    NSInteger port = 0;
    NSDictionary<NSString *, NSString *> *query = nil;
    NSString *fragment = nil;

    if (!VPNParseLink(trimmed, &parsedScheme, &userInfo, &host, &port, &query, &fragment)) {
        return nil;
    }

    Server *server = [[Server alloc] init];
    server.rawLink = trimmed;
    server.host = host;
    server.port = port;
    server.name = fragment.length > 0 ? fragment : [query[@"remarks"] ?: @"" copy];
    server.userId = userInfo;
    server.security = query[@"security"] ?: ([parsedScheme isEqualToString:@"trojan"] ? @"tls" : @"none");
    server.security = [server.security lowercaseString];
    server.network = [(query[@"type"] ?: @"tcp") lowercaseString];

    if (server.network.length == 0) {
        server.network = @"tcp";
    }

    NSString *sni = query[@"sni"];
    if (sni.length == 0) {
        sni = query[@"peer"];
    }
    server.sni = sni ?: @"";
    server.wsPath = query[@"path"] ?: @"/";
    server.wsHost = query[@"host"] ?: @"";
    server.fingerprint = query[@"fp"] ?: @"";
    server.alpn = query[@"alpn"] ?: @"";
    server.tcpHeaderType = query[@"headertype"] ?: @"none";

    NSString *serviceName = query[@"servicename"];
    if (serviceName.length == 0 && [server.network isEqualToString:@"grpc"]) {
        // Часть панелей кладёт имя gRPC-сервиса в path.
        serviceName = [query[@"path"] stringByTrimmingCharactersInSet:
                       [NSCharacterSet characterSetWithCharactersInString:@"/"]];
    }
    server.grpcServiceName = serviceName ?: @"";

    if ([parsedScheme isEqualToString:@"vless"]) {
        server.protocol = ServerProtocolVLESS;
        server.vlessEncryption = query[@"encryption"] ?: @"none";
        server.flow = query[@"flow"] ?: @"";
    } else {
        server.protocol = ServerProtocolTrojan;
        server.flow = @"";
        // Trojan без TLS технически возможен, но такие ссылки почти всегда
        // битые: unsupportedReason скажет об этом прямо.
    }

    return server;
}

+ (Server *)vmessServerFromLink:(NSString *)link
{
    NSRange schemeRange = [link rangeOfString:@"://"];
    if (schemeRange.location == NSNotFound) {
        return nil;
    }

    NSString *payload = [link substringFromIndex:NSMaxRange(schemeRange)];
    payload = VPNTrim(VPNPercentDecode(payload, NO));

    // Некоторые клиенты дописывают к vmess-ссылке #имя.
    NSRange hash = [payload rangeOfString:@"#"];
    if (hash.location != NSNotFound) {
        payload = [payload substringToIndex:hash.location];
    }

    NSString *json = VPNBase64Decode(payload);
    if (json.length == 0 && [payload hasPrefix:@"{"]) {
        json = payload;
    }
    if (json.length == 0) {
        return nil;
    }

    NSData *jsonData = [json dataUsingEncoding:NSUTF8StringEncoding];
    if (jsonData.length == 0) {
        return nil;
    }

    id object = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
    if (![object isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    NSDictionary *dictionary = (NSDictionary *)object;

    NSString *host = VPNTrim(VPNStringValue(dictionary, @"add"));
    NSString *uuid = VPNTrim(VPNStringValue(dictionary, @"id"));
    NSInteger port = VPNIntegerValue(dictionary, @"port", 443);
    if (host.length == 0 || uuid.length == 0 || port <= 0 || port > 65535) {
        return nil;
    }

    Server *server = [[Server alloc] init];
    server.protocol = ServerProtocolVMess;
    server.rawLink = link;
    server.host = host;
    server.port = port;
    server.userId = uuid;
    server.alterId = VPNIntegerValue(dictionary, @"aid", 0);
    server.name = VPNStringValue(dictionary, @"ps");
    server.network = [VPNStringValue(dictionary, @"net") lowercaseString];
    if (server.network.length == 0) {
        server.network = @"tcp";
    }
    server.tcpHeaderType = VPNStringValue(dictionary, @"type");
    if (server.tcpHeaderType.length == 0) {
        server.tcpHeaderType = @"none";
    }
    server.wsHost = VPNStringValue(dictionary, @"host");
    server.wsPath = VPNStringValue(dictionary, @"path");
    if (server.wsPath.length == 0) {
        server.wsPath = @"/";
    }
    server.sni = VPNStringValue(dictionary, @"sni");
    server.fingerprint = VPNStringValue(dictionary, @"fp");
    server.alpn = VPNAlpnValue(dictionary);

    NSString *vmessSecurity = VPNStringValue(dictionary, @"scy");
    server.vmessSecurity = vmessSecurity.length > 0 ? vmessSecurity : @"auto";

    NSString *tls = [VPNStringValue(dictionary, @"tls") lowercaseString];
    if ([tls isEqualToString:@"tls"] || [tls isEqualToString:@"reality"]) {
        server.security = tls;
    } else {
        server.security = @"none";
    }

    if ([server.network isEqualToString:@"grpc"]) {
        // В vmess-json имя gRPC-сервиса обычно лежит в path.
        server.grpcServiceName = [server.wsPath stringByTrimmingCharactersInSet:
                                  [NSCharacterSet characterSetWithCharactersInString:@"/"]];
    }

    return server;
}

// ---------------------------------------------------------------------------

+ (NSArray<Server *> *)serversFromBody:(NSString *)body error:(NSError **)error
{
    NSString *text = VPNStripBOM(VPNTrim(body));
    if (text.length == 0) {
        if (error) {
            *error = VPNMakeError(100, @"Пустой ответ: сервер подписки ничего не вернул.");
        }
        return nil;
    }

    // Подписка обычно приходит как Base64 от списка ссылок. Иногда — как
    // обычный текст. Иногда — как Base64 дважды (встречается у самодельных панелей).
    NSString *decoded = text;
    if (![decoded containsString:@"://"]) {
        for (NSInteger attempt = 0; attempt < 2; attempt++) {
            NSString *next = VPNBase64Decode(decoded);
            if (next.length == 0 || [next isEqualToString:decoded]) {
                break;
            }
            decoded = VPNStripBOM(next);
            if ([decoded containsString:@"://"]) {
                break;
            }
        }
    }

    decoded = VPNTrim(decoded);

    if ([decoded.lowercaseString containsString:@"<html"] ||
        [decoded.lowercaseString containsString:@"<!doctype"]) {
        if (error) {
            *error = VPNMakeError(101,
                @"Сервер вернул HTML-страницу вместо подписки. "
                @"Проверьте URL и срок действия токена.");
        }
        return nil;
    }

    NSMutableArray<Server *> *servers = [NSMutableArray array];
    NSMutableSet<NSString *> *seenLinks = [NSMutableSet set];

    NSArray<NSString *> *lines = [decoded componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet newlineCharacterSet]];
    NSUInteger skippedLines = 0;

    for (NSString *rawLine in lines) {
        NSString *line = VPNTrim(rawLine);
        if (line.length == 0) {
            continue;
        }

        NSArray<NSString *> *candidates = @[ line ];
        // Некоторые панели склеивают несколько ссылок в одну строку через пробел.
        if (VPNCountOccurrences(line, @"://") > 1) {
            NSMutableArray *tokens = [NSMutableArray array];
            for (NSString *token in [line componentsSeparatedByCharactersInSet:
                                     [NSCharacterSet whitespaceCharacterSet]]) {
                if ([token containsString:@"://"]) {
                    [tokens addObject:token];
                }
            }
            if (tokens.count > 0) {
                candidates = tokens;
            }
        }

        for (NSString *candidate in candidates) {
            Server *server = [self serverFromLink:candidate];
            if (server == nil) {
                skippedLines++;
                continue;
            }
            if ([seenLinks containsObject:server.rawLink]) {
                continue;
            }
            [seenLinks addObject:server.rawLink];
            [servers addObject:server];
        }
    }

    if (servers.count == 0) {
        if (error) {
            *error = VPNMakeError(102,
                @"В подписке не найдено поддерживаемых ссылок (vless://, vmess://, trojan://). "
                @"Пропущено строк: %lu.", (unsigned long)skippedLines);
        }
        return nil;
    }

    return servers;
}

// ---------------------------------------------------------------------------

+ (NSString *)cacheFilePath
{
    return [VPNAppSupportDirectory() stringByAppendingPathComponent:VPN_SUBSCRIPTION_CACHE_FILE_NAME];
}

+ (NSString *)cachedBody
{
    NSString *path = [self cacheFilePath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        return nil;
    }

    NSError *error = nil;
    NSString *body = [NSString stringWithContentsOfFile:path
                                               encoding:NSUTF8StringEncoding
                                                  error:&error];
    if (body.length == 0) {
        return nil;
    }
    return body;
}

+ (void)cacheBody:(NSString *)body
{
    if (body.length == 0) {
        return;
    }

    NSError *error = nil;
    if (!VPNEnsureDirectory(VPNAppSupportDirectory(), &error)) {
        return;
    }

    NSString *path = [self cacheFilePath];
    [body writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @0600 }
                                     ofItemAtPath:path
                                            error:NULL];
}

// ---------------------------------------------------------------------------

- (void)loadSubscriptionFromURLString:(NSString *)urlString
                           completion:(SubscriptionCompletion)completion
{
    if (completion == nil) {
        return;
    }

    NSString *candidate = VPNTrim(urlString);
    if (candidate.length == 0) {
        completion(nil, VPNMakeError(200, @"Введите ссылку на подписку."));
        return;
    }

    // Прощаем пользователю отсутствие схемы.
    if (![candidate containsString:@"://"]) {
        candidate = [@"https://" stringByAppendingString:candidate];
    }

    NSURL *url = [NSURL URLWithString:candidate];
    NSString *scheme = url.scheme.lowercaseString;
    if (url == nil || url.host.length == 0 ||
        (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"])) {
        completion(nil, VPNMakeError(201,
            @"Некорректная ссылка. Ожидается http:// или https://."));
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.timeoutInterval = 30.0;
    [request setValue:@"XrayVPN/1.0 (macOS 10.13; x86_64)" forHTTPHeaderField:@"User-Agent"];
    [request setValue:@"*/*" forHTTPHeaderField:@"Accept"];

    NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.timeoutIntervalForRequest = 30.0;
    configuration.timeoutIntervalForResource = 60.0;
    // Подписку качаем напрямую, мимо системного прокси. Иначе при «залипшем»
    // SOCKS-прокси на 10808 запрос уйдёт в неработающий Xray и не загрузится.
    configuration.connectionProxyDictionary = @{
        @"HTTPEnable" : @NO,
        @"HTTPSEnable" : @NO,
        @"SOCKSEnable" : @NO
    };

    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration];

    NSURLSessionDataTask *task =
        [session dataTaskWithRequest:request
                   completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSArray<Server *> *servers = nil;
            NSError *resultError = nil;

            if (error != nil) {
                resultError = VPNMakeError(202,
                    @"Не удалось загрузить подписку: %@", error.localizedDescription);
            } else if (![response isKindOfClass:[NSHTTPURLResponse class]]) {
                resultError = VPNMakeError(203, @"Сервер вернул неожиданный ответ.");
            } else {
                NSInteger status = ((NSHTTPURLResponse *)response).statusCode;
                if (status < 200 || status >= 300) {
                    NSString *snippet = nil;
                    if (data.length > 0) {
                        snippet = [[NSString alloc] initWithData:data
                                                        encoding:NSUTF8StringEncoding];
                    }
                    snippet = VPNTrim(snippet);
                    if (snippet.length > 200) {
                        snippet = [[snippet substringToIndex:200] stringByAppendingString:@"…"];
                    }
                    resultError = VPNMakeError(204,
                        @"Сервер подписки ответил HTTP %ld.%@%@",
                        (long)status,
                        snippet.length > 0 ? @" Ответ: " : @"",
                        snippet.length > 0 ? snippet : @"");
                } else if (data.length == 0) {
                    resultError = VPNMakeError(205, @"Сервер подписки вернул пустой ответ.");
                } else {
                    NSString *body = [[NSString alloc] initWithData:data
                                                           encoding:NSUTF8StringEncoding];
                    if (body.length == 0) {
                        body = [[NSString alloc] initWithData:data
                                                     encoding:NSISOLatin1StringEncoding];
                    }
                    if (body.length == 0) {
                        resultError = VPNMakeError(206,
                            @"Не удалось определить кодировку ответа подписки.");
                    } else {
                        NSError *parseError = nil;
                        servers = [[self class] serversFromBody:body error:&parseError];
                        if (servers.count == 0) {
                            resultError = parseError ?: VPNMakeError(207,
                                @"Не удалось разобрать подписку.");
                        } else {
                            // Кэшируем уже декодированный текст — при следующем
                            // запуске не нужно будет снова ходить в сеть.
                            NSString *decodedForCache = body;
                            if (![body containsString:@"://"]) {
                                NSString *decodedBody = VPNBase64Decode(body);
                                if (decodedBody.length > 0) {
                                    decodedForCache = decodedBody;
                                }
                            }
                            [[self class] cacheBody:decodedForCache];
                        }
                    }
                }
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                completion(servers, resultError);
            });
            [session finishTasksAndInvalidate];
        }];

    [task resume];
}

@end
