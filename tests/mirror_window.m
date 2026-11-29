#import <AppKit/AppKit.h>

// Exercises the window bridge against an invisible test window, without a phone.
static void spinUntil(BOOL (^done)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3];
    while (!done() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
    }
    if (!done()) { fprintf(stderr, "FAIL: mirror bridge did not acknowledge\n"); exit(1); }
}

int main(void) {
    @autoreleasepool {
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 320, 640)
                                                     styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        NSString *path = NSProcessInfo.processInfo.environment[@"LINKDESK_MIRROR_CONTROL"];
        if (!path) return 2;
        for (NSNumber *pinned in @[@NO, @YES, @NO]) {
            NSString *request = NSUUID.UUID.UUIDString;
            NSDictionary *command = @{@"request": request, @"pinned": pinned};
            NSData *data = [NSJSONSerialization dataWithJSONObject:command options:0 error:NULL];
            [data writeToFile:path options:NSDataWritingAtomic error:NULL];
            spinUntil(^BOOL {
                NSData *reply = [NSData dataWithContentsOfFile:[path stringByAppendingString:@".state"]];
                NSDictionary *state = reply ? [NSJSONSerialization JSONObjectWithData:reply options:0 error:NULL] : nil;
                if (state && CFGetTypeID((__bridge CFTypeRef)state[@"pinned"]) != CFBooleanGetTypeID()) {
                    fprintf(stderr, "FAIL: native pin acknowledgement must contain a JSON boolean, not a number\n");
                    exit(1);
                }
                return [state[@"request"] isEqual:request] && [state[@"pinned"] isEqual:pinned]
                    && [state[@"pid"] intValue] == NSProcessInfo.processInfo.processIdentifier;
            });
            NSInteger expected = pinned.boolValue ? NSFloatingWindowLevel : NSNormalWindowLevel;
            if (window.level != expected || window.isVisible) {
                fprintf(stderr, "FAIL: incorrect level or test window unexpectedly shown\n"); return 1;
            }
        }
        [@"not JSON" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
        if (window.level != NSNormalWindowLevel) return 1;
        puts("PASS: native bridge pins/unpins the same invisible window, returns JSON booleans with PID/request and ignores malformed input");
    }
    return 0;
}
