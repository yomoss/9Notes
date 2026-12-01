#import <AppKit/AppKit.h>
int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        [NSApplication sharedApplication];
        NSString *text = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:nil];
        NSPasteboard *board = [NSPasteboard pasteboardWithUniqueName];
        BOOL ok = text && [board setString:text forType:NSPasteboardTypeString] && NSPerformService(@"收集到九条", board);
        [board releaseGlobally];
        return ok ? 0 : 1;
    }
}
