#import <AppKit/AppKit.h>

bool garnet_test_press(void *window) {
    @autoreleasepool {
        NSWindow *host = (__bridge NSWindow *)window;
        for (id node in host.accessibilityChildren) {
            if (![node respondsToSelector:@selector(accessibilityLabel)] ||
                ![[node accessibilityLabel] isEqual:@"Battle skills"]) continue;
            NSRect frame = [node accessibilityFrameInParentSpace];
            // The 160-square logical screen is centered in a 240 x 160 window.
            if (fabs(frame.origin.x - 40) > 0.001 || fabs(frame.origin.y) > 0.001 ||
                fabs(frame.size.width - 160) > 0.001 || fabs(frame.size.height - 160) > 0.001)
                return false;
            return [node accessibilityPerformPress];
        }
        return false;
    }
}
