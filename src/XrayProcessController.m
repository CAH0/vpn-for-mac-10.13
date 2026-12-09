//
//  XrayProcessController.m
//  XrayVPN
//

#import "XrayProcessController.h"
#import "Constants.h"
#import "Utils.h"

#import <signal.h>
#import <unistd.h>

@interface XrayProcessController ()
@property (nonatomic, strong, nullable) NSTask *task;
@property (nonatomic, strong, nullable) NSPipe *stdoutPipe;
@property (nonatomic, strong, nullable) NSPipe *stderrPipe;
@property (nonatomic, strong) NSMutableData *stdoutBuffer;
@property (nonatomic, strong) NSMutableData *stderrBuffer;
@property (nonatomic, strong) NSMutableArray<NSString *> *mutableLogLines;

// atomic: читаются из фонового потока ожидания готовности.
@property (atomic, assign) NSUInteger generation;
@property (atomic, assign) BOOL stopping;
// Пока идёт ожидание готовности, ошибку старта отдаёт completion,
// а не unexpectedExitHandler — иначе пользователь получит два алерта.
@property (atomic, assign) BOOL startInProgress;
// Ошибка старта уже показана через completion; запоздавший terminationHandler
// не должен показывать её второй раз.
@property (atomic, assign) BOOL startFailureReported;
@end

@implementation XrayProcessController
{
    dispatch_queue_t _ioQueue;
    dispatch_queue_t _readyQueue;
}

- (instancetype)initWithBinaryPath:(NSString *)binaryPath
                        configPath:(NSString *)configPath
{
    self = [super init];
    if (self) {
        _binaryPath = [binaryPath copy];
        _configPath = [configPath copy];
        _socksPort = VPN_SOCKS_PORT;
        _stdoutBuffer = [NSMutableData data];
        _stderrBuffer = [NSMutableData data];
        _mutableLogLines = [NSMutableArray array];
        _generation = 0;
        _stopping = NO;
        _startInProgress = NO;
        _startFailureReported = NO;
        _ioQueue = dispatch_queue_create("com.example.xrayvpn.xray-io", DISPATCH_QUEUE_SERIAL);
        _readyQueue = dispatch_queue_create("com.example.xrayvpn.xray-ready", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc
{
    // Последняя линия обороны: не оставляем xray-сироту, если контроллер
    // почему-то умер раньше приложения. Гарантий здесь нет — корректный
    // путь всё равно через -stop.
    if (_stdoutPipe != nil) {
        _stdoutPipe.fileHandleForReading.readabilityHandler = nil;
    }
    if (_stderrPipe != nil) {
        _stderrPipe.fileHandleForReading.readabilityHandler = nil;
    }
    if (_task.isRunning) {
        [_task terminate];
    }
}

- (BOOL)isRunning
{
    NSTask *task = self.task;
    return task != nil && task.isRunning;
}

// ---------------------------------------------------------------------------
// Лог
// ---------------------------------------------------------------------------

- (NSArray<NSString *> *)logLines
{
    @synchronized(self.mutableLogLines) {
        return [self.mutableLogLines copy];
    }
}

- (void)clearLog
{
    @synchronized(self.mutableLogLines) {
        [self.mutableLogLines removeAllObjects];
    }
}

- (void)appendLogLine:(NSString *)line
{
    if (line.length == 0) {
        return;
    }

    @synchronized(self.mutableLogLines) {
        [self.mutableLogLines addObject:line];
        while (self.mutableLogLines.count > 100) {
            [self.mutableLogLines removeObjectAtIndex:0];
        }
    }

    if (self.logHandler != nil) {
        self.logHandler(line);
    }
}

- (NSString *)recentLogText
{
    NSArray<NSString *> *lines = self.logLines;
    if (lines.count == 0) {
        return @"";
    }
    NSUInteger start = lines.count > 12 ? lines.count - 12 : 0;
    NSRange range = NSMakeRange(start, lines.count - start);
    return [[lines subarrayWithRange:range] componentsJoinedByString:@"\n"];
}

- (void)emitLineData:(NSData *)lineData isError:(BOOL)isError
{
    if (lineData.length == 0) {
        return;
    }

    NSString *line = [[NSString alloc] initWithData:lineData encoding:NSUTF8StringEncoding];
    if (line == nil) {
        line = [[NSString alloc] initWithData:lineData encoding:NSISOLatin1StringEncoding];
    }
    if (line == nil) {
        return;
    }

    line = [line stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\r"]];
    if (line.length == 0) {
        return;
    }
    if (isError) {
        line = [@"[stderr] " stringByAppendingString:line];
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(weakSelf) self = weakSelf;
        [self appendLogLine:line];
    });
}

- (void)consumeData:(NSData *)data isError:(BOOL)isError
{
    NSMutableData *buffer = isError ? self.stderrBuffer : self.stdoutBuffer;
    [buffer appendData:data];

    NSData *newline = [NSData dataWithBytes:"\n" length:1];

    while (YES) {
        NSRange range = [buffer rangeOfData:newline
                                    options:0
                                      range:NSMakeRange(0, buffer.length)];
        if (range.location == NSNotFound) {
            break;
        }

        NSData *lineData = [buffer subdataWithRange:NSMakeRange(0, range.location)];
        [buffer replaceBytesInRange:NSMakeRange(0, NSMaxRange(range))
                          withBytes:NULL
                             length:0];
        [self emitLineData:lineData isError:isError];
    }

    // Защита от «бесконечной» строки без \n (например, бинарного мусора).
    if (buffer.length > 64 * 1024) {
        [buffer setLength:0];
    }
}

- (void)installReadHandlerForPipe:(NSPipe *)pipe isError:(BOOL)isError
{
    __weak typeof(self) weakSelf = self;
    dispatch_queue_t queue = _ioQueue;

    pipe.fileHandleForReading.readabilityHandler = ^(NSFileHandle *handle) {
        NSData *data = nil;
        @try {
            data = handle.availableData;
        } @catch (NSException *exception) {
            data = nil;
        }

        if (data.length == 0) {
            handle.readabilityHandler = nil;
            return;
        }

        dispatch_async(queue, ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil) {
                return;
            }
            [self consumeData:data isError:isError];
        });
    };
}

- (void)detachPipes
{
    if (self.stdoutPipe != nil) {
        self.stdoutPipe.fileHandleForReading.readabilityHandler = nil;
    }
    if (self.stderrPipe != nil) {
        self.stderrPipe.fileHandleForReading.readabilityHandler = nil;
    }
    self.stdoutPipe = nil;
    self.stderrPipe = nil;

    // Чистим буферы на очереди ввода-вывода, а не на главном потоке:
    // consumeData: выполняется именно там и не должен гоняться с setLength:.
    NSMutableData *stdoutBuffer = self.stdoutBuffer;
    NSMutableData *stderrBuffer = self.stderrBuffer;
    dispatch_async(_ioQueue, ^{
        [stdoutBuffer setLength:0];
        [stderrBuffer setLength:0];
    });
}

// ---------------------------------------------------------------------------
// Запуск
// ---------------------------------------------------------------------------

- (NSError *)readinessErrorForTask:(NSTask *)task exited:(BOOL)exited
{
    NSMutableString *message = [NSMutableString string];
    if (exited) {
        [message appendFormat:@"Xray завершился сразу после запуска (код %d).",
                              task.terminationStatus];
        if (task.terminationReason == NSTaskTerminationReasonUncaughtSignal) {
            [message appendString:@" Процесс был остановлен сигналом."];
        }
    } else {
        [message appendFormat:
            @"Xray не открыл SOCKS-порт %@:%u за 15 секунд.",
            VPN_SOCKS_HOST, (unsigned int)self.socksPort];
    }

    NSString *tail = [self recentLogText];
    if (tail.length > 0) {
        [message appendFormat:@"\n\nПоследние строки лога:\n%@", tail];
    }
    return VPNMakeError(403, @"%@", message);
}

- (void)startWithCompletion:(XrayStartCompletion)completion
{
    if (completion == nil) {
        return;
    }

    if (self.task != nil) {
        if (self.task.isRunning) {
            completion(NO, VPNMakeError(400, @"Xray уже запущен."));
            return;
        }
        // Процесс уже завершился, но terminationHandler ещё не успел
        // отработать. Убираем остатки.
        self.task = nil;
        [self detachPipes];
    }

    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (self.binaryPath.length == 0 || ![fileManager fileExistsAtPath:self.binaryPath]) {
        completion(NO, VPNMakeError(401,
            @"Бинарник xray не найден: %@. "
            @"Положите его в Contents/Resources/xray (см. scripts/fetch-xray.sh).",
            self.binaryPath ?: @"(путь не задан)"));
        return;
    }

    if (access([self.binaryPath fileSystemRepresentation], X_OK) != 0) {
        completion(NO, VPNMakeError(402,
            @"Файл xray не исполняемый. Выполните: chmod +x \"%@\"",
            self.binaryPath));
        return;
    }

    if (self.configPath.length == 0 || ![fileManager fileExistsAtPath:self.configPath]) {
        completion(NO, VPNMakeError(404,
            @"Файл конфигурации не найден: %@", self.configPath ?: @"(путь не задан)"));
        return;
    }

    if (VPNCanConnectIPv4(VPN_SOCKS_HOST, self.socksPort, 0.2)) {
        completion(NO, VPNMakeError(405,
            @"Порт %@:%u уже занят. Закройте другой VPN-клиент "
            @"или завершите «зависший» процесс xray.",
            VPN_SOCKS_HOST, (unsigned int)self.socksPort));
        return;
    }

    NSPipe *stdoutPipe = [NSPipe pipe];
    NSPipe *stderrPipe = [NSPipe pipe];

    NSTask *task = [[NSTask alloc] init];
    task.launchPath = self.binaryPath;
    task.arguments = @[ @"run", @"-c", self.configPath ];
    task.currentDirectoryPath = [self.configPath stringByDeletingLastPathComponent];
    task.standardOutput = stdoutPipe;
    task.standardError = stderrPipe;
    task.standardInput = [NSFileHandle fileHandleWithNullDevice];

    NSMutableDictionary *environment =
        [[[NSProcessInfo processInfo] environment] mutableCopy];
    // На случай, если конфиг когда-нибудь начнёт использовать geoip/geosite:
    // базы должны лежать рядом с бинарником.
    environment[@"XRAY_LOCATION_ASSET"] = [self.binaryPath stringByDeletingLastPathComponent];
    task.environment = environment;

    self.stdoutPipe = stdoutPipe;
    self.stderrPipe = stderrPipe;
    self.task = task;
    self.stopping = NO;
    self.startInProgress = YES;
    self.startFailureReported = NO;
    self.generation = self.generation + 1;
    NSUInteger generation = self.generation;

    [self installReadHandlerForPipe:stdoutPipe isError:NO];
    [self installReadHandlerForPipe:stderrPipe isError:YES];

    __weak typeof(self) weakSelf = self;
    task.terminationHandler = ^(NSTask *finishedTask) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil) {
            return;
        }

        BOOL intentional = self.stopping;
        int status = finishedTask.terminationStatus;
        BOOL uncaught = (finishedTask.terminationReason == NSTaskTerminationReasonUncaughtSignal);

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil) {
                return;
            }
            if (strongSelf.task == finishedTask) {
                strongSelf.task = nil;
                [strongSelf detachPipes];
            }
            if (!intentional && strongSelf.generation == generation &&
                !strongSelf.startInProgress &&
                !strongSelf.startFailureReported &&
                strongSelf.unexpectedExitHandler != nil) {
                strongSelf.unexpectedExitHandler(status, uncaught);
            }
        });
    };

    @try {
        [task launch];
    } @catch (NSException *exception) {
        self.startInProgress = NO;
        self.task = nil;
        [self detachPipes];
        completion(NO, VPNMakeError(406,
            @"Не удалось запустить xray: %@", exception.reason ?: exception.name));
        return;
    }

    uint16_t port = self.socksPort;
    dispatch_async(_readyQueue, ^{
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15.0];
        BOOL ready = NO;
        BOOL exited = NO;

        while ([deadline timeIntervalSinceNow] > 0) {
            if (weakSelf == nil || weakSelf.generation != generation) {
                return;
            }
            if (!task.isRunning) {
                exited = YES;
                break;
            }
            if (VPNCanConnectIPv4(VPN_SOCKS_HOST, port, 0.25)) {
                ready = YES;
                break;
            }
            usleep(150 * 1000);
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil || self.generation != generation) {
                return;
            }

            self.startInProgress = NO;
            if (ready) {
                completion(YES, nil);
            } else {
                NSError *failure = [self readinessErrorForTask:task exited:exited];
                self.startFailureReported = YES;
                // Если это таймаут, процесс мог остаться живым и держать порт.
                // Гасим его, иначе следующая попытка получит «port busy».
                [self stop];
                completion(NO, failure);
            }
        });
    });
}

// ---------------------------------------------------------------------------
// Остановка
// ---------------------------------------------------------------------------

- (void)stop
{
    self.stopping = YES;
    self.startInProgress = NO;
    self.generation = self.generation + 1;

    NSTask *task = self.task;
    if (task == nil) {
        [self detachPipes];
        return;
    }

    if (task.isRunning) {
        [task terminate];

        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
        while (task.isRunning && [deadline timeIntervalSinceNow] > 0) {
            usleep(100 * 1000);
        }

        if (task.isRunning) {
            kill(task.processIdentifier, SIGKILL);

            NSDate *killDeadline = [NSDate dateWithTimeIntervalSinceNow:1.0];
            while (task.isRunning && [killDeadline timeIntervalSinceNow] > 0) {
                usleep(50 * 1000);
            }
        }
    }

    if (self.task == task) {
        self.task = nil;
    }
    [self detachPipes];
}

@end
