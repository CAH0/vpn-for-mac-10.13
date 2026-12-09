//
//  XrayProcessController.h
//  XrayVPN
//
//  Запуск/остановка xray как дочернего процесса (NSTask) и чтение
//  stdout/stderr в лог. Никаких привилегий: процесс работает от пользователя.
//

#import <Foundation/Foundation.h>
#import <stdint.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^XrayLogHandler)(NSString *line);
typedef void (^XrayStartCompletion)(BOOL success, NSError *_Nullable error);
typedef void (^XrayExitHandler)(int status, BOOL uncaughtSignal);

@interface XrayProcessController : NSObject

@property (nonatomic, copy, nullable) XrayLogHandler logHandler;
@property (nonatomic, copy, nullable) XrayExitHandler unexpectedExitHandler;

@property (nonatomic, copy) NSString *binaryPath;
@property (nonatomic, copy) NSString *configPath;
@property (nonatomic, assign) uint16_t socksPort;

@property (nonatomic, readonly, getter=isRunning) BOOL running;

// Последние 100 строк (включая stderr). Читать/менять — только из главного потока.
@property (nonatomic, readonly) NSArray<NSString *> *logLines;

- (instancetype)initWithBinaryPath:(NSString *)binaryPath
                        configPath:(NSString *)configPath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// Запускает xray и ждёт, пока SOCKS-порт начнёт принимать соединения.
// completion вызывается в главном потоке.
- (void)startWithCompletion:(XrayStartCompletion)completion;

// Синхронно останавливает процесс (SIGTERM, затем SIGKILL). Вызывать из
// главного потока; блокировка — максимум ~4 секунды.
- (void)stop;

- (void)clearLog;

@end

NS_ASSUME_NONNULL_END
