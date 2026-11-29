#import <AppKit/AppKit.h>
#import <sys/stat.h>

// Loaded only into LinkDesk's bundled scrcpy. Window levels must be changed
// inside the owning process; no Accessibility permission or reconnection needed.
__attribute__((constructor)) static void installLinkDeskWindowControl(void) {
    @autoreleasepool {
        NSString *path = NSProcessInfo.processInfo.environment[@"LINKDESK_MIRROR_CONTROL"];
        if (!path.isAbsolutePath) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            __block NSString *acknowledged = nil;
            NSTimer *timer = [NSTimer timerWithTimeInterval:0.15 repeats:YES block:^(NSTimer *unused) {
                NSData *data = [NSData dataWithContentsOfFile:path];
                if (!data || data.length > 4096) return;
                id value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
                if (![value isKindOfClass:NSDictionary.class]) return;
                NSDictionary *command = value;
                NSString *request = command[@"request"];
                NSNumber *pinned = command[@"pinned"];
                if (![request isKindOfClass:NSString.class] || ![pinned isKindOfClass:NSNumber.class]) return;
                NSWindow *mirror = nil;
                for (NSWindow *window in NSApp.windows) {
                    if (![window isKindOfClass:NSPanel.class] && (window.styleMask & NSWindowStyleMaskTitled)
                        && window.frame.size.width > 100 && window.frame.size.height > 100) {
                        mirror = window;
                        break;
                    }
                }
                if (!mirror) return;
                NSInteger level = pinned.boolValue ? NSFloatingWindowLevel : NSNormalWindowLevel;
                if (mirror.level != level) mirror.level = level;
                if ([acknowledged isEqualToString:request]) return;
                // A C comparison boxes as an integer, which JSON encodes as
                // 1/0. Use real Boolean objects for the cross-language reply.
                NSDictionary *state = @{@"request": request, @"pinned": mirror.level == NSFloatingWindowLevel ? @YES : @NO,
                                        @"pid": @(NSProcessInfo.processInfo.processIdentifier)};
                NSData *reply = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
                NSString *statePath = [path stringByAppendingString:@".state"];
                if ([reply writeToFile:statePath options:NSDataWritingAtomic error:NULL]) {
                    chmod(statePath.fileSystemRepresentation, 0600);
                    acknowledged = request;
                }
            }];
            [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        });
    }
}
