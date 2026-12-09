//
//  MainWindowController.h
//  XrayVPN
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, VPNStatus) {
    VPNStatusDisconnected = 0,
    VPNStatusConnecting,
    VPNStatusConnected,
    VPNStatusError
};

@interface MainWindowController : NSWindowController

@property (nonatomic, readonly) VPNStatus status;
@property (nonatomic, readonly, getter=isBusy) BOOL busy;

// Вызывается при каждом изменении статуса (в главном потоке).
@property (nonatomic, copy, nullable) void (^statusChangeHandler)(VPNStatus status, NSString *message);

- (void)toggleConnection:(nullable id)sender;
- (void)loadSubscription:(nullable id)sender;
- (void)resetSystemProxy:(nullable id)sender;
- (void)showAndActivate;

// Предлагает сбросить прокси, если прошлый запуск завершился аварийно.
- (void)checkStaleProxyConfiguration;

// Синхронно останавливает xray, затем (при необходимости) восстанавливает
// системный прокси. completion — в главном потоке.
- (void)shutdownWithCompletion:(void (^)(void))completion;

@end

NS_ASSUME_NONNULL_END
