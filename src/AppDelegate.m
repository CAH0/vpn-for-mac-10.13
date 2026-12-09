//
//  AppDelegate.m
//  XrayVPN
//
//  Жизненный цикл приложения, главное меню и иконка в статус-баре.
//

#import "AppDelegate.h"
#import "Constants.h"
#import "MainWindowController.h"
#import "Utils.h"

static NSColor *AppDelegateStatusColor(VPNStatus status)
{
    switch (status) {
        case VPNStatusConnected:
            return [NSColor colorWithCalibratedRed:0.08 green:0.55 blue:0.22 alpha:1.0];
        case VPNStatusConnecting:
            return [NSColor colorWithCalibratedRed:0.80 green:0.48 blue:0.05 alpha:1.0];
        case VPNStatusError:
            return [NSColor colorWithCalibratedRed:0.72 green:0.12 blue:0.12 alpha:1.0];
        case VPNStatusDisconnected:
        default:
            return [NSColor colorWithCalibratedWhite:0.55 alpha:1.0];
    }
}

@interface AppDelegate ()
@property (nonatomic, strong) MainWindowController *mainWindowController;
@property (nonatomic, strong) NSStatusItem *statusItem;
@property (nonatomic, strong) NSMenuItem *statusMenuItem;
@property (nonatomic, strong) NSMenuItem *toggleMenuItem;
@property (nonatomic, assign) BOOL terminating;

- (void)buildMainMenu;
- (void)buildStatusItem;
- (void)updateStatusItemForStatus:(VPNStatus)status message:(NSString *)message;
- (void)showWindowAction:(id)sender;
- (void)toggleConnectionAction:(id)sender;
- (void)loadSubscriptionAction:(id)sender;
- (void)resetProxyAction:(id)sender;
- (void)showAbout:(id)sender;
- (BOOL)validateMenuItem:(NSMenuItem *)menuItem;
@end

@implementation AppDelegate

- (void)applicationWillFinishLaunching:(NSNotification *)notification
{
    [self buildMainMenu];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    self.mainWindowController = [[MainWindowController alloc] init];

    __weak typeof(self) weakSelf = self;
    self.mainWindowController.statusChangeHandler =
        ^(VPNStatus status, NSString *message) {
            __strong typeof(weakSelf) self = weakSelf;
            [self updateStatusItemForStatus:status message:message];
        };

    [self buildStatusItem];
    [self.mainWindowController showAndActivate];
    [self updateStatusItemForStatus:VPNStatusDisconnected message:@"Отключено"];

    // Окно уже видимо: можно показать sheet, если прошлый запуск оставил прокси.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.mainWindowController checkStaleProxyConfiguration];
    });
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    return NO;
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)flag
{
    [self.mainWindowController showAndActivate];
    return YES;
}

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)sender
{
    if (self.mainWindowController == nil) {
        return NSTerminateNow;
    }
    if (self.terminating) {
        return NSTerminateLater;
    }

    self.terminating = YES;

    // Даём приложению время остановить xray и вернуть настройки прокси.
    // Если пользователь отменит запрос пароля администратора, приложение
    // всё равно завершится — снимок останется, и следующий запуск предложит сброс.
    [self.mainWindowController shutdownWithCompletion:^{
        [NSApp replyToApplicationShouldTerminate:YES];
    }];

    return NSTerminateLater;
}

// ---------------------------------------------------------------------------
// Главное меню
// ---------------------------------------------------------------------------

- (void)buildMainMenu
{
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];

    // Меню приложения.
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] initWithTitle:@"XrayVPN"
                                                         action:nil
                                                  keyEquivalent:@""];
    [mainMenu addItem:appMenuItem];

    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"XrayVPN"];
    NSMenuItem *aboutItem = [[NSMenuItem alloc] initWithTitle:@"О XrayVPN"
                                                       action:@selector(showAbout:)
                                                keyEquivalent:@""];
    aboutItem.target = self;
    [appMenu addItem:aboutItem];
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *hideItem = [[NSMenuItem alloc] initWithTitle:@"Скрыть XrayVPN"
                                                      action:@selector(hide:)
                                               keyEquivalent:@"h"];
    hideItem.target = NSApp;
    [appMenu addItem:hideItem];
    [appMenu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Выход"
                                                      action:@selector(terminate:)
                                               keyEquivalent:@"q"];
    quitItem.target = NSApp;
    [appMenu addItem:quitItem];
    appMenuItem.submenu = appMenu;

    // Подключение.
    NSMenuItem *connectionMenuItem = [[NSMenuItem alloc] initWithTitle:@"Подключение"
                                                                action:nil
                                                         keyEquivalent:@""];
    [mainMenu addItem:connectionMenuItem];

    NSMenu *connectionMenu = [[NSMenu alloc] initWithTitle:@"Подключение"];

    NSMenuItem *showItem = [[NSMenuItem alloc] initWithTitle:@"Показать окно"
                                                      action:@selector(showWindowAction:)
                                               keyEquivalent:@"0"];
    showItem.target = self;
    [connectionMenu addItem:showItem];

    NSMenuItem *loadItem = [[NSMenuItem alloc] initWithTitle:@"Загрузить подписку"
                                                      action:@selector(loadSubscriptionAction:)
                                               keyEquivalent:@"r"];
    loadItem.target = self;
    [connectionMenu addItem:loadItem];

    NSMenuItem *toggleItem = [[NSMenuItem alloc] initWithTitle:@"Подключить"
                                                         action:@selector(toggleConnectionAction:)
                                                  keyEquivalent:@"k"];
    toggleItem.target = self;
    [connectionMenu addItem:toggleItem];
    connectionMenuItem.submenu = connectionMenu;

    // Прокси.
    NSMenuItem *proxyMenuItem = [[NSMenuItem alloc] initWithTitle:@"Прокси"
                                                           action:nil
                                                    keyEquivalent:@""];
    [mainMenu addItem:proxyMenuItem];

    NSMenu *proxyMenu = [[NSMenu alloc] initWithTitle:@"Прокси"];
    NSMenuItem *resetItem = [[NSMenuItem alloc] initWithTitle:@"Сбросить системный прокси"
                                                       action:@selector(resetProxyAction:)
                                                keyEquivalent:@""];
    resetItem.target = self;
    [proxyMenu addItem:resetItem];
    proxyMenuItem.submenu = proxyMenu;

    NSApp.mainMenu = mainMenu;
}

// ---------------------------------------------------------------------------
// Статус-бар
// ---------------------------------------------------------------------------

- (void)buildStatusItem
{
    self.statusItem = [[NSStatusBar systemStatusBar]
        statusItemWithLength:NSVariableStatusItemLength];
    self.statusItem.button.font = [NSFont systemFontOfSize:12];
    self.statusItem.button.toolTip = @"XrayVPN";

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"XrayVPN"];

    NSMenuItem *showItem = [[NSMenuItem alloc] initWithTitle:@"Показать окно"
                                                      action:@selector(showWindowAction:)
                                               keyEquivalent:@""];
    showItem.target = self;
    [menu addItem:showItem];
    [menu addItem:[NSMenuItem separatorItem]];

    self.statusMenuItem = [[NSMenuItem alloc] initWithTitle:@"Отключено"
                                                     action:nil
                                              keyEquivalent:@""];
    self.statusMenuItem.enabled = NO;
    [menu addItem:self.statusMenuItem];

    self.toggleMenuItem = [[NSMenuItem alloc] initWithTitle:@"Подключить"
                                                     action:@selector(toggleConnectionAction:)
                                              keyEquivalent:@""];
    self.toggleMenuItem.target = self;
    [menu addItem:self.toggleMenuItem];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *resetItem = [[NSMenuItem alloc] initWithTitle:@"Сбросить системный прокси"
                                                       action:@selector(resetProxyAction:)
                                                keyEquivalent:@""];
    resetItem.target = self;
    [menu addItem:resetItem];
    [menu addItem:[NSMenuItem separatorItem]];

    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"Выход"
                                                      action:@selector(terminate:)
                                               keyEquivalent:@""];
    quitItem.target = NSApp;
    [menu addItem:quitItem];

    self.statusItem.menu = menu;
}

- (void)updateStatusItemForStatus:(VPNStatus)status message:(NSString *)message
{
    if (self.statusItem == nil) {
        return;
    }

    NSColor *color = AppDelegateStatusColor(status);
    NSString *dot = @"●";
    NSMutableAttributedString *title = [[NSMutableAttributedString alloc]
        initWithString:[NSString stringWithFormat:@"%@ VPN", dot]];
    [title addAttribute:NSForegroundColorAttributeName
                  value:color
                  range:NSMakeRange(0, title.length)];
    [title addAttribute:NSFontAttributeName
                  value:[NSFont systemFontOfSize:12]
                  range:NSMakeRange(0, title.length)];
    self.statusItem.button.attributedTitle = title;

    self.statusMenuItem.title = message.length > 0 ? message : @"Отключено";
    self.toggleMenuItem.title = (status == VPNStatusConnected) ? @"Отключить" : @"Подключить";
    self.toggleMenuItem.enabled = !self.mainWindowController.isBusy;
}

// ---------------------------------------------------------------------------
// Действия меню
// ---------------------------------------------------------------------------

- (void)showWindowAction:(id)sender
{
    [self.mainWindowController showAndActivate];
}

- (void)toggleConnectionAction:(id)sender
{
    [self.mainWindowController toggleConnection:sender];
}

- (void)loadSubscriptionAction:(id)sender
{
    [self.mainWindowController showAndActivate];
    [self.mainWindowController loadSubscription:sender];
}

- (void)resetProxyAction:(id)sender
{
    [self.mainWindowController resetSystemProxy:sender];
}

- (void)showAbout:(id)sender
{
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"XrayVPN %@", VPN_APP_VERSION];
    alert.informativeText =
        @"Клиент VLESS / VMess / Trojan для macOS 10.13 High Sierra.\n\n"
        @"Xray-core работает локально и слушает SOCKS5 на 127.0.0.1:10808. "
        @"Системный прокси настраивается через networksetup.\n\n"
        @"Reality-серверы этой сборкой не поддерживаются.";
    [alert addButtonWithTitle:@"OK"];
    [alert runModal];
}

- (BOOL)validateMenuItem:(NSMenuItem *)menuItem
{
    if (menuItem == self.toggleMenuItem ||
        menuItem.action == @selector(toggleConnectionAction:)) {
        return self.mainWindowController != nil && !self.mainWindowController.isBusy;
    }
    if (menuItem.action == @selector(loadSubscriptionAction:)) {
        return self.mainWindowController != nil && !self.mainWindowController.isBusy;
    }
    if (menuItem.action == @selector(resetProxyAction:)) {
        return self.mainWindowController != nil;
    }
    return YES;
}

@end
