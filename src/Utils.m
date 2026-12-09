//
//  Utils.m
//  XrayVPN
//

#import "Utils.h"
#import "Constants.h"

#import <sys/socket.h>
#import <sys/select.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <stdarg.h>
#import <string.h>

NSString *VPNTrim(NSString *value)
{
    if (value == nil) {
        return @"";
    }
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSString *VPNBase64Decode(NSString *value)
{
    if (value.length == 0) {
        return nil;
    }

    // Убираем все пробелы/переводы строк: подписки часто приходят
    // «нарезанными» на строки по 76 символов.
    NSString *clean = [[value componentsSeparatedByCharactersInSet:
                        [NSCharacterSet whitespaceAndNewlineCharacterSet]] componentsJoinedByString:@""];
    if (clean.length == 0) {
        return nil;
    }

    // URL-safe Base64 (RFC 4648 §5), который используют некоторые панели.
    clean = [clean stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    clean = [clean stringByReplacingOccurrencesOfString:@"_" withString:@"/"];

    NSUInteger remainder = clean.length % 4;
    if (remainder == 1) {
        // Такая длина невозможна для корректного Base64.
        return nil;
    }
    if (remainder > 0) {
        NSMutableString *padded = [clean mutableCopy];
        for (NSUInteger i = remainder; i < 4; i++) {
            [padded appendString:@"="];
        }
        clean = padded;
    }

    NSData *data = [[NSData alloc] initWithBase64EncodedString:clean
                                                       options:0];
    if (data.length == 0) {
        // На некоторых панелях встречаются «мусорные» символы (например, \r
        // внутри строки). Пробуем ещё раз в мягком режиме.
        data = [[NSData alloc] initWithBase64EncodedString:clean
                                                   options:NSDataBase64DecodingIgnoreUnknownCharacters];
    }
    if (data.length == 0) {
        return nil;
    }

    NSString *decoded = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (decoded == nil) {
        // Старые подписки иногда отдают Windows-1251/ISO-8859-1.
        decoded = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    }
    return decoded;
}

static int VPNHexValue(unsigned char c)
{
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

NSString *VPNPercentDecode(NSString *value, BOOL plusAsSpace)
{
    if (value.length == 0) {
        return @"";
    }

    NSData *input = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (input.length == 0) {
        return value;
    }

    const unsigned char *bytes = (const unsigned char *)input.bytes;
    NSMutableData *output = [NSMutableData dataWithCapacity:input.length];

    for (NSUInteger i = 0; i < input.length; i++) {
        unsigned char c = bytes[i];
        if (c == '%' && (i + 2) < input.length) {
            int high = VPNHexValue(bytes[i + 1]);
            int low = VPNHexValue(bytes[i + 2]);
            if (high >= 0 && low >= 0) {
                unsigned char decoded = (unsigned char)((high << 4) | low);
                [output appendBytes:&decoded length:1];
                i += 2;
                continue;
            }
        }
        if (c == '+' && plusAsSpace) {
            unsigned char space = ' ';
            [output appendBytes:&space length:1];
            continue;
        }
        [output appendBytes:&c length:1];
    }

    NSString *result = [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding];
    return result ?: value;
}

NSDictionary<NSString *, NSString *> *VPNParseQuery(NSString *query)
{
    NSMutableDictionary<NSString *, NSString *> *result = [NSMutableDictionary dictionary];
    if (query.length == 0) {
        return result;
    }

    NSArray<NSString *> *pairs = [query componentsSeparatedByString:@"&"];
    for (NSString *pair in pairs) {
        if (pair.length == 0) {
            continue;
        }
        NSRange equals = [pair rangeOfString:@"="];
        NSString *rawKey = pair;
        NSString *rawValue = @"";
        if (equals.location != NSNotFound) {
            rawKey = [pair substringToIndex:equals.location];
            rawValue = [pair substringFromIndex:NSMaxRange(equals)];
        }
        NSString *key = [VPNPercentDecode(rawKey, YES) lowercaseString];
        NSString *value = VPNPercentDecode(rawValue, YES);
        if (key.length == 0 || result[key] != nil) {
            continue;
        }
        result[key] = value ?: @"";
    }
    return result;
}

NSString *VPNAppSupportDirectory(void)
{
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                                     NSUserDomainMask,
                                                                     YES);
    NSString *base = paths.firstObject;
    if (base.length == 0) {
        base = [@"~/Library/Application Support" stringByExpandingTildeInPath];
    }
    return [base stringByAppendingPathComponent:VPN_APP_NAME];
}

BOOL VPNEnsureDirectory(NSString *path, NSError **error)
{
    if (path.length == 0) {
        if (error) {
            *error = VPNMakeError(1, @"Пустой путь к каталогу.");
        }
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDirectory = NO;
    BOOL exists = [fm fileExistsAtPath:path isDirectory:&isDirectory];

    if (exists) {
        if (!isDirectory) {
            if (error) {
                *error = VPNMakeError(2, @"Путь «%@» существует, но это не каталог.", path);
            }
            return NO;
        }
        return YES;
    }

    // 0700: каталог содержит UUID/пароли серверов.
    NSDictionary *attributes = @{ NSFilePosixPermissions : @0700 };
    BOOL created = [fm createDirectoryAtPath:path
                 withIntermediateDirectories:YES
                                  attributes:attributes
                                       error:error];
    if (!created) {
        return NO;
    }

    // createDirectoryAtPath:attributes: применяет атрибуты только к
    // последнему компоненту и не на всех версиях macOS. Закрепляем явно.
    [fm setAttributes:attributes ofItemAtPath:path error:NULL];
    return YES;
}

BOOL VPNCanConnectIPv4(NSString *host, uint16_t port, NSTimeInterval timeout)
{
    if (host.length == 0 || port == 0) {
        return NO;
    }

    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    address.sin_port = htons(port);

    const char *hostCString = host.UTF8String;
    if (hostCString == NULL) {
        return NO;
    }
    if (inet_pton(AF_INET, hostCString, &address.sin_addr) != 1) {
        return NO;
    }

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        return NO;
    }

    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) {
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    }

    BOOL connected = NO;
    int rc = connect(fd, (struct sockaddr *)&address, sizeof(address));
    if (rc == 0) {
        connected = YES;
    } else if (errno == EINPROGRESS || errno == EALREADY) {
        fd_set writeSet;
        FD_ZERO(&writeSet);
        FD_SET(fd, &writeSet);

        struct timeval tv;
        tv.tv_sec = (time_t)timeout;
        tv.tv_usec = (suseconds_t)((timeout - (NSTimeInterval)tv.tv_sec) * 1000000.0);

        int selected = select(fd + 1, NULL, &writeSet, NULL, &tv);
        if (selected > 0) {
            int socketError = 0;
            socklen_t length = sizeof(socketError);
            if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length) == 0) {
                connected = (socketError == 0);
            }
        }
    }

    close(fd);
    return connected;
}

NSError *VPNMakeError(NSInteger code, NSString *format, ...)
{
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);

    return [NSError errorWithDomain:VPN_ERROR_DOMAIN
                               code:code
                           userInfo:@{ NSLocalizedDescriptionKey : message ?: @"Неизвестная ошибка" }];
}
