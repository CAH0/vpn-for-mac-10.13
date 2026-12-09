//
//  MainWindowController.m
//  XrayVPN
//

#import "MainWindowController.h"
#import "Constants.h"
#import "Server.h"
#import "SubscriptionManager.h"
#import "SystemProxyManager.h"
#import "Utils.h"
#import "XrayConfigBuilder.h"
#import "XrayProcessController.h"

#import <float.h>

static NSColor *VPNColorForStatus(VPNStatus status)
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
            return [NSColor colorWithCalibratedWhite:0.42 alpha:1.0];
    }
}

@interface MainWindowController () <NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate>

@property (nonatomic, assign, readwrite) VPNStatus status;
@property (nonatomic, assign) BOOL loadingSubscription;
@property (nonatomic, assign) BOOL proxyEnabled;
@property (nonatomic, assign) BOOL shuttingDown;
@property (atomic, assign) NSUInteger operationToken;

@property (nonatomic, strong) NSMutableArray<Server *> *servers;
@property (nonatomic, assign) NSInteger selectedIndex;
@property (nonatomic, strong) NSMutableArray<NSString *> *logLines;

@property (nonatomic, strong) SubscriptionManager *subscriptionManager;
@property (nonatomic, strong) XrayProcessController *xrayController;
@property (nonatomic, strong) SystemProxyManager *proxyManager;

@property (nonatomic, strong) NSTextField *urlLabel;
@property (nonatomic, strong) NSTextField *subscriptionField;
@property (nonatomic, strong) NSButton *loadButton;
@property (nonatomic, strong) NSProgressIndicator *spinner;
@property (nonatomic, strong) NSTextField *serversLabel;
@property (nonatomic, strong) NSTableView *tableView;
@property (nonatomic, strong) NSScrollView *serverScrollView;
@property (nonatomic, strong) NSButton *connectButton;
@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSTextField *socksLabel;
@property (nonatomic, strong) NSTextField *logLabel;
@property (nonatomic, strong) NSTextView *logTextView;
@property (nonatomic, strong) NSScrollView *logScrollView;

- (void)buildInterface;
- (void)layoutContent;
- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font;
- (NSButton *)makeButton:(NSString *)title action:(SEL)action;
- (void)setStatus:(VPNStatus)status message:(NSString *)message;
- (void)updateControls;
- (void)appendLogLine:(NSString *)line;
- (void)restoreSavedState;
- (void)showErrorWithTitle:(NSString *)title message:(NSString *)message;
- (Server *)selectedServer;
- (void)connectSelectedServer;
- (void)disconnect;
- (void)performProxyReset;
- (void)handleXrayUnexpectedExitWithStatus:(int)status uncaughtSignal:(BOOL)uncaughtSignal;
- (void)tableDoubleClick:(id)sender;

@end

@implementation MainWindowController
{
    dispatch_queue_t _proxyQueue;
}

- (instancetype)init
{
    NSRect frame = NSMakeRect(0, 0, 820, 660);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
        styleMask:(NSWindowStyleMaskTitled |
                   NSWindowStyleMaskClosable |
                   NSWindowStyleMaskMiniaturizable |
                   NSWindowStyleMaskResizable)
        backing:NSBackingStoreBuffered
        defer:NO];
    window.title = @"XrayVPN — VLESS / VMess / Trojan";
    window.minSize = NSMakeSize(720, 580);
    [window center];
    [window setFrameAutosaveName:@"XrayVPNMainWindow"];

    self = [super initWithWindow:window];
    if (self) {
        _servers = [NSMutableArray array];
        _logLines = [NSMutableArray array];
        _selectedIndex = -1;
        _status = VPNStatusDisconnected;
        _loadingSubscription = NO;
        _proxyEnabled = NO;
        _shuttingDown = NO;
        _operationToken = 0;
        _proxyQueue = dispatch_queue_create("com.example.xrayvpn.proxy", DISPATCH_QUEUE_SERIAL);

        _subscriptionManager = [[SubscriptionManager alloc] init];
        _proxyManager = [[SystemProxyManager alloc] init];

        NSString *binaryPath = [[NSBundle mainBundle] pathForResource:@"xray" ofType:nil];
        if (binaryPath.length == 0) {
            binaryPath = [[[NSBundle mainBundle] resourcePath] stringByAppendingPathComponent:@"xray"];
        }
        NSString *configPath = [VPNAppSupportDirectory()
            stringByAppendingPathComponent:VPN_CONFIG_FILE_NAME];
        _xrayController = [[XrayProcessController alloc] initWithBinaryPath:binaryPath ?: @""
                                                                 configPath:configPath];
        _xrayController.socksPort = VPN_SOCKS_PORT;

        __weak typeof(self) weakSelf = self;
        _xrayController.logHandler = ^(NSString *line) {
            __strong typeof(weakSelf) self = weakSelf;
            [self appendLogLine:line];
        };
        _xrayController.unexpectedExitHandler = ^(int status, BOOL uncaughtSignal) {
            __strong typeof(weakSelf) self = weakSelf;
            [self handleXrayUnexpectedExitWithStatus:status uncaughtSignal:uncaughtSignal];
        };

        window.delegate = self;
        [self buildInterface];
        [self restoreSavedState];
        [self setStatus:VPNStatusDisconnected message:@"Отключено"];
    }
    return self;
}

// ---------------------------------------------------------------------------
// UI
// ---------------------------------------------------------------------------

- (NSTextField *)makeLabel:(NSString *)text font:(NSFont *)font
{
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    label.stringValue = text;
    label.bezeled = NO;
    label.drawsBackground = NO;
    label.editable = NO;
    label.selectable = NO;
    label.font = font;
    label.cell.lineBreakMode = NSLineBreakByTruncatingTail;
    return label;
}

- (NSButton *)makeButton:(NSString *)title action:(SEL)action
{
    NSButton *button = [[NSButton alloc] initWithFrame:NSZeroRect];
    button.title = title;
    button.bezelStyle = NSBezelStyleRounded;
    button.font = [NSFont systemFontOfSize:13];
    button.target = self;
    button.action = action;
    return button;
}

- (void)buildInterface
{
    NSView *content = [[NSView alloc] initWithFrame:self.window.contentView.bounds];
    content.autoresizesSubviews = NO;
    self.window.contentView = content;

    NSTextField *urlLabel = [self makeLabel:@"Ссылка подписки:"
                                      font:[NSFont systemFontOfSize:12]];
    self.urlLabel = urlLabel;
    [content addSubview:urlLabel];

    self.subscriptionField = [[NSTextField alloc] initWithFrame:NSZeroRect];
    self.subscriptionField.font = [NSFont systemFontOfSize:13];
    self.subscriptionField.placeholderString = @"https://example.com/sub/...";
    self.subscriptionField.bezeled = YES;
    self.subscriptionField.drawsBackground = YES;
    self.subscriptionField.editable = YES;
    self.subscriptionField.selectable = YES;
    self.subscriptionField.target = self;
    self.subscriptionField.action = @selector(loadSubscription:);
    [content addSubview:self.subscriptionField];

    self.loadButton = [self makeButton:@"Загрузить подписку" action:@selector(loadSubscription:)];
    [content addSubview:self.loadButton];

    self.spinner = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.indeterminate = YES;
    self.spinner.displayedWhenStopped = NO;
    [content addSubview:self.spinner];

    NSTextField *serversLabel = [self makeLabel:@"Серверы (двойной клик — подключиться):"
                                          font:[NSFont systemFontOfSize:12]];
    [content addSubview:serversLabel];
    self.serversLabel = serversLabel;

    self.tableView = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 700, 300)];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"server"];
    column.title = @"Сервер";
    column.width = 700;
    column.minWidth = 200;
    column.dataCell = [[NSTextFieldCell alloc] init];
    [self.tableView addTableColumn:column];
    self.tableView.headerView = nil;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.allowsMultipleSelection = NO;
    self.tableView.usesAlternatingRowBackgroundColors = YES;
    self.tableView.rowHeight = 24;
    self.tableView.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    self.tableView.target = self;
    self.tableView.doubleAction = @selector(tableDoubleClick:);
    self.tableView.autoresizingMask = NSViewWidthSizable;

    self.serverScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.serverScrollView.hasVerticalScroller = YES;
    self.serverScrollView.autohidesScrollers = YES;
    self.serverScrollView.borderType = NSBezelBorder;
    self.serverScrollView.documentView = self.tableView;
    [content addSubview:self.serverScrollView];

    self.connectButton = [self makeButton:@"Подключить" action:@selector(toggleConnection:)];
    self.connectButton.font = [NSFont boldSystemFontOfSize:13];
    [content addSubview:self.connectButton];

    self.statusLabel = [self makeLabel:@"Отключено" font:[NSFont boldSystemFontOfSize:13]];
    self.statusLabel.textColor = VPNColorForStatus(VPNStatusDisconnected);
    [content addSubview:self.statusLabel];

    self.socksLabel = [self makeLabel:[NSString stringWithFormat:@"SOCKS5: %@:%d",
                                       VPN_SOCKS_HOST, VPN_SOCKS_PORT]
                                 font:[NSFont systemFontOfSize:11]];
    self.socksLabel.textColor = [NSColor colorWithCalibratedWhite:0.45 alpha:1.0];
    self.socksLabel.alignment = NSTextAlignmentRight;
    [content addSubview:self.socksLabel];

    NSTextField *logLabel = [self makeLabel:@"Лог Xray (последние 100 строк):"
                                      font:[NSFont systemFontOfSize:12]];
    [content addSubview:logLabel];
    self.logLabel = logLabel;

    self.logTextView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 700, 150)];
    self.logTextView.editable = NO;
    self.logTextView.selectable = YES;
    self.logTextView.richText = NO;
    self.logTextView.allowsUndo = NO;
    self.logTextView.drawsBackground = YES;
    self.logTextView.backgroundColor = [NSColor colorWithCalibratedWhite:0.97 alpha:1.0];
    self.logTextView.textColor = [NSColor colorWithCalibratedWhite:0.10 alpha:1.0];
    self.logTextView.textContainerInset = NSMakeSize(4, 4);
    self.logTextView.minSize = NSMakeSize(0, 0);
    self.logTextView.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    self.logTextView.verticallyResizable = YES;
    self.logTextView.horizontallyResizable = NO;
    self.logTextView.autoresizingMask = NSViewWidthSizable;
    self.logTextView.textContainer.widthTracksTextView = YES;
    self.logTextView.textContainer.containerSize = NSMakeSize(FLT_MAX, FLT_MAX);
    NSFont *logFont = [NSFont fontWithName:@"Menlo" size:11];
    if (logFont == nil) {
        logFont = [NSFont userFixedPitchFontOfSize:11];
    }
    self.logTextView.font = logFont;

    self.logScrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    self.logScrollView.hasVerticalScroller = YES;
    self.logScrollView.autohidesScrollers = YES;
    self.logScrollView.borderType = NSBezelBorder;
    self.logScrollView.documentView = self.logTextView;
    [content addSubview:self.logScrollView];

    [self layoutContent];
}

- (void)layoutContent
{
    NSRect bounds = self.window.contentView.bounds;
    CGFloat width = bounds.size.width;
    CGFloat height = bounds.size.height;
    CGFloat margin = 18.0;

    CGFloat topY = height - margin - 26.0;
    CGFloat urlLabelWidth = 120.0;
    CGFloat buttonWidth = 180.0;
    CGFloat spinnerWidth = 20.0;

    CGFloat fieldX = margin + urlLabelWidth + 8.0;
    CGFloat buttonX = width - margin - buttonWidth;
    CGFloat spinnerX = buttonX - 8.0 - spinnerWidth;
    CGFloat fieldWidth = MAX(120.0, spinnerX - 8.0 - fieldX);

    self.urlLabel.frame = NSMakeRect(margin, topY + 4.0, urlLabelWidth, 18.0);
    self.subscriptionField.frame = NSMakeRect(fieldX, topY, fieldWidth, 24.0);
    self.spinner.frame = NSMakeRect(spinnerX, topY + 5.0, spinnerWidth, 16.0);
    self.loadButton.frame = NSMakeRect(buttonX, topY - 1.0, buttonWidth, 26.0);

    CGFloat serversLabelY = topY - 26.0;
    self.serversLabel.frame = NSMakeRect(margin, serversLabelY, width - margin * 2.0, 17.0);

    CGFloat tableTop = serversLabelY - 8.0;
    CGFloat tableBottom = 252.0;
    CGFloat tableHeight = MAX(100.0, tableTop - tableBottom);
    self.serverScrollView.frame = NSMakeRect(margin, tableBottom, width - margin * 2.0, tableHeight);

    NSRect tableFrame = self.tableView.frame;
    tableFrame.size.width = MAX(100.0, self.serverScrollView.contentSize.width);
    tableFrame.size.height = MAX(self.serverScrollView.contentSize.height,
                                 self.servers.count * self.tableView.rowHeight + 8.0);
    self.tableView.frame = tableFrame;

    self.connectButton.frame = NSMakeRect(margin, 204.0, 170.0, 32.0);

    CGFloat statusX = margin + 170.0 + 14.0;
    CGFloat socksWidth = 190.0;
    CGFloat statusWidth = MAX(120.0, width - margin - socksWidth - 12.0 - statusX);
    self.statusLabel.frame = NSMakeRect(statusX, 211.0, statusWidth, 20.0);
    self.socksLabel.frame = NSMakeRect(width - margin - socksWidth, 211.0, socksWidth, 18.0);

    self.logLabel.frame = NSMakeRect(margin, 182.0, width - margin * 2.0, 17.0);
    CGFloat logTop = 174.0;
    CGFloat logBottom = margin;
    self.logScrollView.frame = NSMakeRect(margin, logBottom, width - margin * 2.0,
                                           MAX(80.0, logTop - logBottom));

    NSRect textFrame = self.logTextView.frame;
    textFrame.size.width = MAX(100.0, self.logScrollView.contentSize.width);
    textFrame.size.height = MAX(80.0, self.logScrollView.contentSize.height);
    self.logTextView.frame = textFrame;
}

- (void)windowDidResize:(NSNotification *)notification
{
    [self layoutContent];
}

- (BOOL)windowShouldClose:(id)sender
{
    // Приложение живёт в статус-баре; закрытие окна — это не выход.
    [self.window orderOut:nil];
    return NO;
}

- (void)showAndActivate
{
    [self showWindow:nil];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

// ---------------------------------------------------------------------------
// Статус
// ---------------------------------------------------------------------------

- (BOOL)isBusy
{
    return self.loadingSubscription || self.status == VPNStatusConnecting;
}

- (void)setStatus:(VPNStatus)status message:(NSString *)message
{
    _status = status;

    NSString *text = message;
    if (text.length == 0) {
        switch (status) {
            case VPNStatusConnected:    text = @"Подключено"; break;
            case VPNStatusConnecting:   text = @"Подключение…"; break;
            case VPNStatusError:        text = @"Ошибка"; break;
            case VPNStatusDisconnected:
            default:                    text = @"Отключено"; break;
        }
    }

    self.statusLabel.stringValue = text;
    self.statusLabel.toolTip = text;
    self.statusLabel.textColor = VPNColorForStatus(status);
    [self updateControls];

    if (self.statusChangeHandler != nil) {
        self.statusChangeHandler(status, text);
    }
}

- (void)updateControls
{
    BOOL busy = self.isBusy;
    // Пока VPN подключён, менять подписку/сервер нельзя: иначе UI будет
    // показывать один сервер, а Xray — работать с другим.
    BOOL canConfigure = !busy && self.status != VPNStatusConnected;

    self.subscriptionField.enabled = canConfigure;
    self.loadButton.enabled = canConfigure;
    self.tableView.enabled = canConfigure;
    self.connectButton.enabled = !busy;
    self.connectButton.title = (self.status == VPNStatusConnected) ? @"Отключить" : @"Подключить";

    self.spinner.hidden = !self.loadingSubscription;
    if (self.loadingSubscription) {
        [self.spinner startAnimation:nil];
    } else {
        [self.spinner stopAnimation:nil];
    }
}

- (void)appendLogLine:(NSString *)line
{
    if (line.length == 0) {
        return;
    }

    [self.logLines addObject:line];
    while (self.logLines.count > 100) {
        [self.logLines removeObjectAtIndex:0];
    }

    NSString *joined = [self.logLines componentsJoinedByString:@"\n"];
    self.logTextView.string = joined;
    NSFont *logFont = [NSFont fontWithName:@"Menlo" size:11];
    if (logFont == nil) {
        logFont = [NSFont userFixedPitchFontOfSize:11];
    }
    self.logTextView.font = logFont;
    [self.logTextView scrollRangeToVisible:NSMakeRange(joined.length, 0)];
}

// ---------------------------------------------------------------------------
// Подписка
// ---------------------------------------------------------------------------

- (void)restoreSavedState
{
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *savedURL = [defaults stringForKey:VPN_DEFAULTS_SUBSCRIPTION_URL];
    if (savedURL.length > 0) {
        self.subscriptionField.stringValue = savedURL;
    }

    NSString *cached = [SubscriptionManager cachedBody];
    if (cached.length > 0) {
        NSError *error = nil;
        NSArray<Server *> *servers = [SubscriptionManager serversFromBody:cached error:&error];
        if (servers.count > 0) {
            self.servers = [servers mutableCopy];
            [self.tableView reloadData];

            NSInteger savedIndex = [defaults integerForKey:VPN_DEFAULTS_SELECTED_SERVER];
            if (savedIndex < 0 || savedIndex >= (NSInteger)servers.count) {
                savedIndex = 0;
            }
            self.selectedIndex = savedIndex;
            [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)savedIndex]
                       byExtendingSelection:NO];
            [self.tableView scrollRowToVisible:savedIndex];
            [self appendLogLine:[NSString stringWithFormat:
                @"Загружен кэш подписки: %lu сервер(ов).", (unsigned long)servers.count]];
        }
    }
}

- (void)loadSubscription:(id)sender
{
    if (self.isBusy) {
        return;
    }
    if (self.status == VPNStatusConnected) {
        [self showErrorWithTitle:@"VPN подключён"
                         message:@"Сначала отключитесь, затем загружайте новую подписку."];
        return;
    }

    NSString *url = VPNTrim(self.subscriptionField.stringValue);
    if (url.length == 0) {
        [self showErrorWithTitle:@"Нет ссылки"
                         message:@"Введите URL подписки."];
        return;
    }

    [[NSUserDefaults standardUserDefaults] setObject:url
                                              forKey:VPN_DEFAULTS_SUBSCRIPTION_URL];

    self.loadingSubscription = YES;
    [self setStatus:VPNStatusDisconnected message:@"Загрузка подписки…"];

    __weak typeof(self) weakSelf = self;
    [self.subscriptionManager loadSubscriptionFromURLString:url
        completion:^(NSArray<Server *> *servers, NSError *error) {
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil || self.shuttingDown) {
                return;
            }

            self.loadingSubscription = NO;

            if (servers.count == 0) {
                NSString *message = error.localizedDescription ?: @"Неизвестная ошибка.";
                [self setStatus:VPNStatusError message:@"Ошибка загрузки подписки"];
                [self appendLogLine:[@"Ошибка подписки: " stringByAppendingString:message]];
                [self showErrorWithTitle:@"Не удалось загрузить подписку" message:message];
                return;
            }

            self.servers = [servers mutableCopy];
            [self.tableView reloadData];
            self.selectedIndex = 0;
            [self.tableView selectRowIndexes:[NSIndexSet indexSetWithIndex:0]
                       byExtendingSelection:NO];
            [self.tableView scrollRowToVisible:0];
            [self layoutContent];

            [self appendLogLine:[NSString stringWithFormat:
                @"Подписка загружена: %lu сервер(ов).", (unsigned long)servers.count]];
            [self setStatus:VPNStatusDisconnected
                    message:[NSString stringWithFormat:@"Загружено серверов: %lu",
                             (unsigned long)servers.count]];
        }];
}

// ---------------------------------------------------------------------------
// Подключение / отключение
// ---------------------------------------------------------------------------

- (Server *)selectedServer
{
    NSInteger row = self.selectedIndex;
    if (row < 0 || row >= (NSInteger)self.servers.count) {
        row = self.tableView.selectedRow;
    }
    if (row < 0 || row >= (NSInteger)self.servers.count) {
        return nil;
    }
    return self.servers[(NSUInteger)row];
}

- (void)toggleConnection:(id)sender
{
    if (self.isBusy) {
        return;
    }

    if (self.status == VPNStatusConnected) {
        [self disconnect];
    } else {
        [self connectSelectedServer];
    }
}

- (void)tableDoubleClick:(id)sender
{
    if (self.isBusy) {
        return;
    }
    if (self.tableView.selectedRow >= 0) {
        self.selectedIndex = self.tableView.selectedRow;
    }
    [self toggleConnection:nil];
}

- (void)connectSelectedServer
{
    if (self.isBusy) {
        return;
    }

    Server *server = [self selectedServer];
    if (server == nil) {
        [self showErrorWithTitle:@"Сервер не выбран"
                         message:@"Загрузите подписку и выберите сервер в списке."];
        return;
    }

    NSString *unsupported = [server unsupportedReason];
    if (unsupported.length > 0) {
        [self showErrorWithTitle:@"Сервер не поддерживается"
                         message:[NSString stringWithFormat:
                             @"%@\n\nВыберите другой сервер. Reality-серверы на macOS 10.13 "
                             @"этой сборкой не поддерживаются — см. README.", unsupported]];
        return;
    }

    NSError *error = nil;
    NSData *json = [XrayConfigBuilder JSONDataForServer:server error:&error];
    if (json == nil) {
        [self setStatus:VPNStatusError message:@"Ошибка конфигурации"];
        [self showErrorWithTitle:@"Не удалось собрать config.json"
                         message:error.localizedDescription ?: @"Неизвестная ошибка."];
        return;
    }

    NSError *directoryError = nil;
    if (!VPNEnsureDirectory(VPNAppSupportDirectory(), &directoryError)) {
        [self setStatus:VPNStatusError message:@"Ошибка каталога данных"];
        [self showErrorWithTitle:@"Не удалось создать каталог данных"
                         message:directoryError.localizedDescription ?: @"Неизвестная ошибка."];
        return;
    }

    NSString *configPath = [VPNAppSupportDirectory()
        stringByAppendingPathComponent:VPN_CONFIG_FILE_NAME];

    if (![json writeToFile:configPath options:NSDataWritingAtomic error:&error]) {
        [self setStatus:VPNStatusError message:@"Ошибка записи config.json"];
        [self showErrorWithTitle:@"Не удалось записать config.json"
                         message:error.localizedDescription ?: @"Неизвестная ошибка."];
        return;
    }
    [[NSFileManager defaultManager] setAttributes:@{ NSFilePosixPermissions : @0600 }
                                     ofItemAtPath:configPath
                                            error:NULL];

    self.xrayController.configPath = configPath;
    [self.xrayController clearLog];
    [self.logLines removeAllObjects];
    [self appendLogLine:[NSString stringWithFormat:@"=== Запуск Xray для «%@» (%@) ===",
                         server.displayName, [server protocolLabel]]];
    [self appendLogLine:[NSString stringWithFormat:@"Конфигурация: %@", configPath]];

    self.operationToken = self.operationToken + 1;
    NSUInteger token = self.operationToken;

    [self setStatus:VPNStatusConnecting message:@"Запуск Xray…"];

    __weak typeof(self) weakSelf = self;
    [self.xrayController startWithCompletion:^(BOOL success, NSError *error) {
        __strong typeof(weakSelf) self = weakSelf;
        if (self == nil || self.operationToken != token || self.shuttingDown) {
            return;
        }

        if (!success) {
            [self setStatus:VPNStatusError message:@"Xray не запустился"];
            [self appendLogLine:[@"Ошибка запуска Xray: "
                stringByAppendingString:error.localizedDescription ?: @"неизвестная ошибка"]];
            [self showErrorWithTitle:@"Xray не запустился"
                             message:error.localizedDescription ?: @"Неизвестная ошибка."];
            return;
        }

        [self appendLogLine:@"Xray запущен, включаю системный прокси…"];
        [self appendLogLine:@"Если macOS запросит пароль администратора — это для networksetup."];
        [self setStatus:VPNStatusConnecting message:@"Включение системного прокси…"];

        dispatch_async(_proxyQueue, ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (strongSelf == nil || strongSelf.operationToken != token) {
                return;
            }

            NSError *proxyError = nil;
            BOOL ok = [strongSelf.proxyManager enableSOCKSProxyOnAllServices:&proxyError];

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) self = weakSelf;
                if (self == nil || self.operationToken != token) {
                    return;
                }

                if (!ok) {
                    [self.xrayController stop];
                    [self setStatus:VPNStatusError message:@"Прокси не включён"];
                    NSString *detail = proxyError.localizedDescription ?: @"Неизвестная ошибка.";
                    [self appendLogLine:[@"Ошибка системного прокси: " stringByAppendingString:detail]];
                    [self showErrorWithTitle:@"Не удалось включить системный прокси"
                                     message:[NSString stringWithFormat:
                                         @"%@\n\nЕсли настройки прокси остались включёнными, "
                                         @"используйте меню «Прокси → Сбросить системный прокси».", detail]];
                    return;
                }

                self.proxyEnabled = YES;
                [self appendLogLine:@"Системный SOCKS-прокси включён (127.0.0.1:10808)."];
                [self setStatus:VPNStatusConnected message:@"Подключено"];
            });
        });
    }];
}

- (void)disconnect
{
    self.operationToken = self.operationToken + 1;
    NSUInteger token = self.operationToken;

    [self setStatus:VPNStatusConnecting message:@"Отключение…"];

    BOOL needRestore = self.proxyEnabled || [self.proxyManager hasStaleConfiguration];

    __weak typeof(self) weakSelf = self;
    dispatch_async(_proxyQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.operationToken != token) {
            return;
        }

        BOOL ok = YES;
        NSError *error = nil;
        if (needRestore) {
            ok = [strongSelf.proxyManager disableSOCKSProxyRestoringPrevious:&error];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil || self.operationToken != token) {
                return;
            }

            [self.xrayController stop];
            self.proxyEnabled = NO;

            if (ok) {
                [self appendLogLine:@"Прокси восстановлен, Xray остановлен."];
                [self setStatus:VPNStatusDisconnected message:@"Отключено"];
            } else {
                NSString *detail = error.localizedDescription ?: @"Неизвестная ошибка.";
                [self appendLogLine:[@"Ошибка восстановления прокси: " stringByAppendingString:detail]];
                [self setStatus:VPNStatusError message:@"Прокси не восстановлен"];
                [self showErrorWithTitle:@"Не удалось восстановить настройки прокси"
                                 message:[NSString stringWithFormat:
                                     @"%@\n\nНажмите «Прокси → Сбросить системный прокси» "
                                     @"или выполните scripts/reset-proxy.sh.", detail]];
            }
        });
    });
}

// ---------------------------------------------------------------------------
// Аварийные ситуации и сброс
// ---------------------------------------------------------------------------

- (void)handleXrayUnexpectedExitWithStatus:(int)status uncaughtSignal:(BOOL)uncaughtSignal
{
    if (self.shuttingDown) {
        return;
    }

    NSString *line = [NSString stringWithFormat:
        @"Xray неожиданно завершился (код %d%@).",
        status, uncaughtSignal ? @", сигнал" : @""];
    [self appendLogLine:line];

    if (self.status == VPNStatusDisconnected) {
        return;
    }

    self.operationToken = self.operationToken + 1;
    NSUInteger token = self.operationToken;

    [self setStatus:VPNStatusError message:@"Xray завершился"];

    // Восстанавливаем прокси всегда, когда процесс был активен: снимок мог
    // ещё не успеть сохраниться, а enableSOCKS уже выполняться. Очередь
    // _proxyQueue гарантирует, что disable встанет после enable.
    __weak typeof(self) weakSelf = self;
    dispatch_async(_proxyQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.operationToken != token) {
            return;
        }

        NSError *error = nil;
        BOOL ok = [strongSelf.proxyManager disableSOCKSProxyRestoringPrevious:&error];

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil || self.operationToken != token) {
                return;
            }

            self.proxyEnabled = NO;
            NSMutableString *message = [NSMutableString stringWithString:line];
            if (ok) {
                [message appendString:@"\n\nСистемный прокси возвращён в исходное состояние."];
            } else {
                [message appendFormat:@"\n\nНе удалось восстановить прокси: %@\n"
                    @"Используйте «Прокси → Сбросить системный прокси».",
                    error.localizedDescription ?: @"неизвестная ошибка"];
            }
            [self showErrorWithTitle:@"Xray завершился" message:message];
        });
    });
}

- (void)resetSystemProxy:(id)sender
{
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Сбросить системный прокси?";
    alert.informativeText = @"SOCKS-прокси будет выключен на всех сетевых сервисах. "
                            @"Если VPN подключён, он будет остановлен.";
    [alert addButtonWithTitle:@"Сбросить"];
    [alert addButtonWithTitle:@"Отмена"];

    __weak typeof(self) weakSelf = self;
    if (self.window.isVisible) {
        [alert beginSheetModalForWindow:self.window
                      completionHandler:^(NSModalResponse response) {
            if (response == NSAlertFirstButtonReturn) {
                __strong typeof(weakSelf) self = weakSelf;
                [self performProxyReset];
            }
        }];
    } else if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self performProxyReset];
    }
}

- (void)performProxyReset
{
    self.operationToken = self.operationToken + 1;
    NSUInteger token = self.operationToken;

    [self.xrayController stop];
    self.proxyEnabled = NO;
    [self setStatus:VPNStatusConnecting message:@"Сброс системного прокси…"];

    __weak typeof(self) weakSelf = self;
    dispatch_async(_proxyQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil || strongSelf.operationToken != token) {
            return;
        }

        NSError *error = nil;
        BOOL ok = [strongSelf.proxyManager resetSOCKSProxyToOff:&error];

        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) self = weakSelf;
            if (self == nil || self.operationToken != token) {
                return;
            }

            if (ok) {
                [self appendLogLine:@"Системный прокси сброшен."];
                [self setStatus:VPNStatusDisconnected message:@"Прокси выключен"];
            } else {
                [self setStatus:VPNStatusError message:@"Сброс прокси не удался"];
                [self showErrorWithTitle:@"Не удалось сбросить прокси"
                                 message:error.localizedDescription ?: @"Неизвестная ошибка."];
            }
        });
    });
}

- (void)checkStaleProxyConfiguration
{
    if (![self.proxyManager hasStaleConfiguration]) {
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"Прокси мог остаться включённым";
    alert.informativeText = @"Похоже, прошлый запуск завершился аварийно. "
                            @"Системный SOCKS-прокси может указывать на неработающий Xray. "
                            @"Вернуть настройки?";
    [alert addButtonWithTitle:@"Сбросить прокси"];
    [alert addButtonWithTitle:@"Оставить как есть"];

    __weak typeof(self) weakSelf = self;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response == NSAlertFirstButtonReturn) {
            __strong typeof(weakSelf) self = weakSelf;
            [self performProxyReset];
        }
    }];
}

- (void)shutdownWithCompletion:(void (^)(void))completion
{
    BOOL wasActive = (self.status == VPNStatusConnecting ||
                      self.status == VPNStatusConnected ||
                      self.proxyEnabled);

    self.shuttingDown = YES;
    self.operationToken = self.operationToken + 1;

    [self.xrayController stop];

    // Если приложение вообще не трогало прокси — не выключаем чужой SOCKS.
    // Если соединение было активно (в том числе в процессе включения прокси),
    // восстановление обязательно: enable мог уже выполниться.
    BOOL needRestore = wasActive || [self.proxyManager hasStaleConfiguration];
    if (!needRestore) {
        if (completion) {
            completion();
        }
        return;
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(_proxyQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (strongSelf == nil) {
            if (completion) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion();
                });
            }
            return;
        }

        NSError *error = nil;
        [strongSelf.proxyManager disableSOCKSProxyRestoringPrevious:&error];

        dispatch_async(dispatch_get_main_queue(), ^{
            if (completion) {
                completion();
            }
        });
    });
}

// ---------------------------------------------------------------------------
// Ошибки
// ---------------------------------------------------------------------------

- (void)showErrorWithTitle:(NSString *)title message:(NSString *)message
{
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title ?: @"Ошибка";
    alert.informativeText = message ?: @"";
    [alert addButtonWithTitle:@"OK"];

    if (self.window.isVisible) {
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
    } else {
        [alert runModal];
    }
}

// ---------------------------------------------------------------------------
// NSTableViewDataSource / Delegate
// ---------------------------------------------------------------------------

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    return (NSInteger)self.servers.count;
}

- (id)tableView:(NSTableView *)tableView
    objectValueForTableColumn:(NSTableColumn *)tableColumn
                          row:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)self.servers.count) {
        return @"";
    }
    Server *server = self.servers[(NSUInteger)row];
    return [NSString stringWithFormat:@"%@  ·  %@", server.displayName,
            [server protocolLabel]];
}

- (void)tableView:(NSTableView *)tableView
    willDisplayCell:(id)cell
     forTableColumn:(NSTableColumn *)tableColumn
               row:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)self.servers.count) {
        return;
    }
    NSCell *tableCell = (NSCell *)cell;
    Server *server = self.servers[(NSUInteger)row];
    if ([server unsupportedReason] != nil) {
        tableCell.textColor = [NSColor colorWithCalibratedWhite:0.55 alpha:1.0];
    } else {
        tableCell.textColor = [NSColor colorWithCalibratedWhite:0.10 alpha:1.0];
    }
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification
{
    NSInteger row = self.tableView.selectedRow;
    self.selectedIndex = row;
    if (row >= 0) {
        [[NSUserDefaults standardUserDefaults] setInteger:row
                                                   forKey:VPN_DEFAULTS_SELECTED_SERVER];
    }
}

@end
