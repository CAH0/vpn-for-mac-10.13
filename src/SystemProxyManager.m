//
//  SystemProxyManager.m
//  XrayVPN
//

#import "SystemProxyManager.h"
#import "Constants.h"
#import "Utils.h"

static NSString *const kNetworksetupPath = @"/usr/sbin/networksetup";
static NSString *const kOsascriptPath = @"/usr/bin/osascript";

// Экранирование для /bin/sh: оборачиваем в одинарные кавычки,
// а встречающиеся одинарные кавычки заменяем на '\''.
static NSString *VPNShellQuote(NSString *value)
{
    NSString *escaped = [value stringByReplacingOccurrencesOfString:@"'"
                                                        withString:@"'\\''"];
    return [NSString stringWithFormat:@"'%@'", escaped];
}

// Экранирование для строкового литерала AppleScript.
static NSString *VPNAppleScriptQuote(NSString *value)
{
    NSMutableString *escaped = [value mutableCopy];
    [escaped replaceOccurrencesOfString:@"\\"
                             withString:@"\\\\"
                                options:0
                                  range:NSMakeRange(0, escaped.length)];
    [escaped replaceOccurrencesOfString:@"\""
                             withString:@"\\\""
                                options:0
                                  range:NSMakeRange(0, escaped.length)];
    [escaped replaceOccurrencesOfString:@"\n"
                             withString:@" "
                                options:0
                                  range:NSMakeRange(0, escaped.length)];
    [escaped replaceOccurrencesOfString:@"\r"
                             withString:@" "
                                options:0
                                  range:NSMakeRange(0, escaped.length)];
    return escaped;
}

@implementation SystemProxyManager

// ---------------------------------------------------------------------------
// Запуск networksetup
// ---------------------------------------------------------------------------

- (NSInteger)runNetworksetupWithArguments:(NSArray<NSString *> *)arguments
                                   output:(NSString **)output
{
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = kNetworksetupPath;
    task.arguments = arguments;

    NSPipe *stdoutPipe = [NSPipe pipe];
    NSPipe *stderrPipe = [NSPipe pipe];
    task.standardOutput = stdoutPipe;
    task.standardError = stderrPipe;

    @try {
        [task launch];
    } @catch (NSException *exception) {
        if (output) {
            *output = [NSString stringWithFormat:@"Не удалось запустить networksetup: %@",
                                                 exception.reason ?: exception.name];
        }
        return -1;
    }

    [task waitUntilExit];

    NSData *stdoutData = [stdoutPipe.fileHandleForReading readDataToEndOfFile];
    NSData *stderrData = [stderrPipe.fileHandleForReading readDataToEndOfFile];

    NSString *stdoutString = [[NSString alloc] initWithData:stdoutData
                                                   encoding:NSUTF8StringEncoding];
    NSString *stderrString = [[NSString alloc] initWithData:stderrData
                                                   encoding:NSUTF8StringEncoding];
    if (stdoutString == nil) {
        stdoutString = [[NSString alloc] initWithData:stdoutData encoding:NSISOLatin1StringEncoding];
    }
    if (stderrString == nil) {
        stderrString = [[NSString alloc] initWithData:stderrData encoding:NSISOLatin1StringEncoding];
    }

    if (output) {
        NSMutableString *combined = [NSMutableString string];
        if (stdoutString.length > 0) {
            [combined appendString:stdoutString];
        }
        if (stderrString.length > 0) {
            if (combined.length > 0) {
                [combined appendString:@"\n"];
            }
            [combined appendString:stderrString];
        }
        *output = combined;
    }

    return task.terminationStatus;
}

- (NSString *)outputDescriptionForCommand:(NSArray<NSString *> *)arguments
                                   output:(NSString *)output
{
    NSString *joined = [arguments componentsJoinedByString:@" "];
    NSString *trimmed = VPNTrim(output);
    if (trimmed.length > 500) {
        trimmed = [trimmed substringToIndex:500];
    }
    if (trimmed.length == 0) {
        return [NSString stringWithFormat:@"networksetup %@", joined];
    }
    return [NSString stringWithFormat:@"networksetup %@\n%@", joined, trimmed];
}

// ---------------------------------------------------------------------------
// Сервисы и снимок настроек
// ---------------------------------------------------------------------------

+ (NSArray<NSString *> *)currentNetworkServices
{
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = kNetworksetupPath;
    task.arguments = @[ @"-listallnetworkservices" ];

    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSFileHandle fileHandleWithNullDevice];

    @try {
        [task launch];
    } @catch (NSException *exception) {
        return @[];
    }

    [task waitUntilExit];
    if (task.terminationStatus != 0) {
        return @[];
    }

    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text.length == 0) {
        return @[];
    }

    NSMutableArray<NSString *> *services = [NSMutableArray array];
    NSArray<NSString *> *lines = [text componentsSeparatedByCharactersInSet:
                                  [NSCharacterSet newlineCharacterSet]];

    for (NSString *rawLine in lines) {
        NSString *line = VPNTrim(rawLine);
        if (line.length == 0) {
            continue;
        }
        // Строка-пояснение: "An asterisk (*) denotes that a network service is disabled."
        if ([line containsString:@"(*)"]) {
            continue;
        }
        if ([line hasPrefix:@"*"]) {
            // Сервис выключен — трогать не нужно.
            continue;
        }
        [services addObject:line];
    }

    return services;
}

- (NSDictionary<NSString *, id> *)proxyStateForService:(NSString *)service
{
    NSString *output = nil;
    NSInteger status = [self runNetworksetupWithArguments:
                        @[ @"-getsocksfirewallproxy", service ]
                                                   output:&output];
    if (status != 0) {
        return nil;
    }

    NSMutableDictionary<NSString *, id> *state = [NSMutableDictionary dictionary];
    state[@"enabled"] = @NO;
    state[@"server"] = @"";
    state[@"port"] = @0;

    for (NSString *rawLine in [output componentsSeparatedByCharactersInSet:
                               [NSCharacterSet newlineCharacterSet]]) {
        NSRange colon = [rawLine rangeOfString:@":"];
        if (colon.location == NSNotFound) {
            continue;
        }
        NSString *key = VPNTrim([rawLine substringToIndex:colon.location]).lowercaseString;
        NSString *value = VPNTrim([rawLine substringFromIndex:NSMaxRange(colon)]);

        if ([key isEqualToString:@"enabled"]) {
            state[@"enabled"] = @([value.lowercaseString isEqualToString:@"yes"]);
        } else if ([key isEqualToString:@"server"]) {
            state[@"server"] = value;
        } else if ([key isEqualToString:@"port"]) {
            state[@"port"] = @([value integerValue]);
        }
    }

    return state;
}

- (NSDictionary<NSString *, NSDictionary<NSString *, id> *> *)loadSnapshot
{
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:VPN_DEFAULTS_PROXY_SNAPSHOT];
    if (![stored isKindOfClass:[NSDictionary class]]) {
        return nil;
    }
    return (NSDictionary *)stored;
}

- (void)saveSnapshot:(NSDictionary<NSString *, NSDictionary<NSString *, id> *> *)snapshot
{
    [[NSUserDefaults standardUserDefaults] setObject:snapshot
                                              forKey:VPN_DEFAULTS_PROXY_SNAPSHOT];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (void)removeSnapshot
{
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:VPN_DEFAULTS_PROXY_SNAPSHOT];
    [[NSUserDefaults standardUserDefaults] synchronize];
}

- (NSDictionary<NSString *, NSDictionary<NSString *, id> *> *)captureSnapshotForServices:
    (NSArray<NSString *> *)services
{
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *service in services) {
        NSDictionary *state = [self proxyStateForService:service];
        if (state != nil) {
            snapshot[service] = state;
        }
    }
    return snapshot;
}

- (BOOL)hasStaleConfiguration
{
    return [self loadSnapshot].count > 0;
}

// ---------------------------------------------------------------------------
// Выполнение набора команд, при необходимости — с правами администратора
// ---------------------------------------------------------------------------

- (BOOL)looksLikePrivilegeError:(NSString *)output
{
    NSString *lower = output.lowercaseString;
    NSArray<NSString *> *needles = @[
        @"must be root",
        @"admin",
        @"not authorized",
        @"privilege",
        @"sudo"
    ];
    for (NSString *needle in needles) {
        if ([lower containsString:needle]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)runCommandsWithAdministratorPrivileges:(NSArray<NSArray<NSString *> *> *)commands
                                         error:(NSError **)error
{
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSArray<NSString *> *arguments in commands) {
        NSMutableArray<NSString *> *quoted = [NSMutableArray arrayWithObject:kNetworksetupPath];
        for (NSString *argument in arguments) {
            [quoted addObject:VPNShellQuote(argument)];
        }
        [parts addObject:[quoted componentsJoinedByString:@" "]];
    }

    NSString *shellCommand = [parts componentsJoinedByString:@" && "];
    NSString *script = [NSString stringWithFormat:
        @"do shell script \"%@\" with administrator privileges "
        @"with prompt \"XrayVPN needs administrator access to change the system SOCKS proxy.\"",
        VPNAppleScriptQuote(shellCommand)];

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = kOsascriptPath;
    task.arguments = @[ @"-e", script ];

    NSPipe *stdoutPipe = [NSPipe pipe];
    NSPipe *stderrPipe = [NSPipe pipe];
    task.standardOutput = stdoutPipe;
    task.standardError = stderrPipe;

    @try {
        [task launch];
    } @catch (NSException *exception) {
        if (error) {
            *error = VPNMakeError(500,
                @"Не удалось запросить права администратора: %@",
                exception.reason ?: exception.name);
        }
        return NO;
    }

    [task waitUntilExit];

    NSData *stderrData = [stderrPipe.fileHandleForReading readDataToEndOfFile];
    NSString *stderrText = [[NSString alloc] initWithData:stderrData
                                                 encoding:NSUTF8StringEncoding];
    if (stderrText.length == 0) {
        stderrText = [[NSString alloc] initWithData:stderrData
                                           encoding:NSISOLatin1StringEncoding];
    }

    if (task.terminationStatus == 0) {
        return YES;
    }

    NSString *lower = stderrText.lowercaseString ?: @"";
    if ([lower containsString:@"user canceled"] ||
        [lower containsString:@"отменено"] ||
        [lower containsString:@"-128"]) {
        if (error) {
            *error = VPNMakeError(501,
                @"Изменение системного прокси отменено: нет прав администратора.");
        }
        return NO;
    }

    if (error) {
        NSString *detail = VPNTrim(stderrText);
        *error = VPNMakeError(502,
            @"Не удалось изменить системный прокси.%@%@",
            detail.length > 0 ? @" " : @"",
            detail.length > 500 ? [detail substringToIndex:500] : detail);
    }
    return NO;
}

- (BOOL)runCommands:(NSArray<NSArray<NSString *> *> *)commands
              error:(NSError **)error
{
    if (commands.count == 0) {
        return YES;
    }

    NSString *failureOutput = nil;
    NSArray<NSString *> *failedCommand = nil;

    for (NSArray<NSString *> *arguments in commands) {
        NSString *output = nil;
        NSInteger status = [self runNetworksetupWithArguments:arguments output:&output];
        if (status != 0 || [self looksLikePrivilegeError:output ?: @""]) {
            failedCommand = arguments;
            failureOutput = output;
            break;
        }
    }

    if (failedCommand == nil) {
        return YES;
    }

    if ([self looksLikePrivilegeError:failureOutput ?: @""]) {
        // Все команды повторяем одним пакетом: пользователь увидит
        // максимум один запрос пароля, а не по одному на сервис.
        return [self runCommandsWithAdministratorPrivileges:commands error:error];
    }

    if (error) {
        *error = VPNMakeError(503,
            @"networksetup завершился с ошибкой:\n%@",
            [self outputDescriptionForCommand:failedCommand
                                       output:failureOutput ?: @""]);
    }
    return NO;
}

// ---------------------------------------------------------------------------
// Публичные операции
// ---------------------------------------------------------------------------

- (BOOL)enableSOCKSProxyOnAllServices:(NSError **)error
{
    NSArray<NSString *> *services = [[self class] currentNetworkServices];
    if (services.count == 0) {
        if (error) {
            *error = VPNMakeError(510,
                @"Не удалось получить список сетевых сервисов macOS. "
                @"Проверьте, что networksetup доступен.");
        }
        return NO;
    }

    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *snapshot = [self loadSnapshot];
    if (snapshot.count == 0) {
        snapshot = [self captureSnapshotForServices:services];
        [self saveSnapshot:snapshot];
    }

    NSMutableArray<NSArray<NSString *> *> *commands = [NSMutableArray array];
    NSString *portString = [NSString stringWithFormat:@"%d", VPN_SOCKS_PORT];

    for (NSString *service in services) {
        [commands addObject:@[ @"-setsocksfirewallproxy", service, VPN_SOCKS_HOST, portString ]];
        [commands addObject:@[ @"-setsocksfirewallproxystate", service, @"on" ]];
    }

    NSError *applyError = nil;
    if (![self runCommands:commands error:&applyError]) {
        if (error) {
            *error = applyError;
        }
        return NO;
    }

    return YES;
}

- (BOOL)disableSOCKSProxyRestoringPrevious:(NSError **)error
{
    NSDictionary<NSString *, NSDictionary<NSString *, id> *> *snapshot = [self loadSnapshot];
    NSMutableArray<NSArray<NSString *> *> *commands = [NSMutableArray array];

    if (snapshot.count > 0) {
        for (NSString *service in snapshot) {
            // Проверяем, что сервис ещё существует. Он может быть сейчас
            // выключен (звёздочка в списке) — это не мешает вернуть настройки.
            if ([self proxyStateForService:service] == nil) {
                continue;
            }

            NSDictionary *state = snapshot[service];
            BOOL wasEnabled = [state[@"enabled"] boolValue];
            NSString *server = state[@"server"];
            NSInteger port = [state[@"port"] integerValue];

            if (wasEnabled && server.length > 0 && port > 0 && port <= 65535) {
                [commands addObject:@[
                    @"-setsocksfirewallproxy", service, server,
                    [NSString stringWithFormat:@"%ld", (long)port]
                ]];
                [commands addObject:@[ @"-setsocksfirewallproxystate", service, @"on" ]];
            } else {
                [commands addObject:@[ @"-setsocksfirewallproxystate", service, @"off" ]];
            }
        }
    } else {
        // Снимка нет (например, пользователь нажал «Сбросить» после падения) —
        // просто выключаем прокси на всех активных сервисах.
        for (NSString *service in [[self class] currentNetworkServices]) {
            [commands addObject:@[ @"-setsocksfirewallproxystate", service, @"off" ]];
        }
    }

    NSError *applyError = nil;
    if (![self runCommands:commands error:&applyError]) {
        if (error) {
            *error = applyError;
        }
        return NO;
    }

    [self removeSnapshot];
    return YES;
}

- (BOOL)resetSOCKSProxyToOff:(NSError **)error
{
    NSArray<NSString *> *services = [[self class] currentNetworkServices];
    if (services.count == 0) {
        if (error) {
            *error = VPNMakeError(511, @"Не удалось получить список сетевых сервисов macOS.");
        }
        return NO;
    }

    NSMutableArray<NSArray<NSString *> *> *commands = [NSMutableArray array];
    for (NSString *service in services) {
        [commands addObject:@[ @"-setsocksfirewallproxystate", service, @"off" ]];
    }

    NSError *applyError = nil;
    if (![self runCommands:commands error:&applyError]) {
        if (error) {
            *error = applyError;
        }
        return NO;
    }

    [self removeSnapshot];
    return YES;
}

@end
