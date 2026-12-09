//
//  main.m
//  XrayVPN
//
//  Точка входа. Nib-файла нет: интерфейс строится кодом, поэтому
//  сборка не требует ibtool и одинаково работает на Xcode 9.4 / 10.13.
//

#import <Cocoa/Cocoa.h>
#import "AppDelegate.h"

// Глобальная сильная ссылка: NSApplication.delegate — weak/assign,
// без неё делегат может быть освобождён до запуска run loop.
static AppDelegate *gAppDelegate = nil;

int main(int argc, const char *argv[])
{
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];

        gAppDelegate = [[AppDelegate alloc] init];
        application.delegate = gAppDelegate;
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];

        [application run];
    }
    return 0;
}
