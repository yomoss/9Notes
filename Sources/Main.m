#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <ImageIO/ImageIO.h>
#import <Quartz/Quartz.h>

#define FM NSFileManager.defaultManager
#define UD NSUserDefaults.standardUserDefaults
static NSString *join(NSString *a, NSString *b) { return [a stringByAppendingPathComponent:b]; }
static NSString *uuid(void) { return NSUUID.UUID.UUIDString; }
static NSString *dateText(NSDate *d) { return [NSDateFormatter localizedStringFromDate:d dateStyle:NSDateFormatterShortStyle timeStyle:NSDateFormatterShortStyle]; }
static void fail(NSString *reason) { @throw [NSException exceptionWithName:@"NineNotesError" reason:reason userInfo:nil]; }
static void check(BOOL ok, NSError *e) { if (!ok) fail(e.localizedDescription ?: @"文件操作失败"); }
static void mkdirp(NSString *path) { NSError *e=nil; BOOL ok=[FM createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:&e]; check(ok,e); }
static void copyFile(NSString *a, NSString *b) { NSError *e=nil; BOOL ok=[FM copyItemAtPath:a toPath:b error:&e]; check(ok,e); }
static void moveFile(NSString *a, NSString *b) { NSError *e=nil; BOOL ok=[FM moveItemAtPath:a toPath:b error:&e]; check(ok,e); }
static void writeText(NSString *s, NSString *path) { NSError *e=nil; BOOL ok=[s writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&e]; check(ok,e); }
static NSString *readText(NSString *path) { NSError *e=nil; NSString *s=[NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:&e]; check(s!=nil,e); return s; }
static void alert(NSString *s) { NSAlert *a=[NSAlert new]; a.messageText=s; [a runModal]; }
static NSInteger ask(NSString *title, NSString *detail, NSArray *buttons) {
    NSAlert *a=[NSAlert new]; a.messageText=title; a.informativeText=detail;
    for(NSString *s in buttons) [a addButtonWithTitle:s];
    return [a runModal]-NSAlertFirstButtonReturn;
}
static NSColor *color(int i) {
    static const int rgb[]={0xFAE6C8,0xF9D9D5,0xF0D9E8,0xE2DCF7,0xD6E2FA,0xD6EAF1,0xCFEADF,0xE2ECCF,0xF8EDBA};
    int c=rgb[i%9]; return [NSColor colorWithSRGBRed:(c>>16)/255. green:((c>>8)&255)/255. blue:(c&255)/255. alpha:1];
}
@interface Store : NSObject
@property(copy) NSString *root;
@property(strong) NSMutableArray *slots,*trash;
-(instancetype)initAt:(NSString*)root;
-(void)save;
@end
@implementation Store
-(instancetype)initAt:(NSString*)root {
    if((self=[super init])) {
        _root=root; mkdirp(join(root,@"notes"));
        NSString *path=join(root,@"index.plist");
        if([FM fileExistsAtPath:path]) {
            NSDictionary *d=[NSDictionary dictionaryWithContentsOfFile:path];
            if([d[@"slots"] count]!=9 || ![d[@"trash"] isKindOfClass:NSArray.class]) fail(@"无法读取九格索引，请从备份恢复。");
            _slots=[d[@"slots"] mutableCopy]; _trash=[d[@"trash"] mutableCopy];
        } else { _slots=[NSMutableArray new]; _trash=[NSMutableArray new]; for(int i=0;i<9;i++) [_slots addObject:@""]; }
    } return self;
}
-(void)save {
    NSError *e=nil;
    NSData *data=[NSPropertyListSerialization dataWithPropertyList:@{@"slots":_slots,@"trash":_trash} format:NSPropertyListBinaryFormat_v1_0 options:0 error:&e]; check(data!=nil,e);
    BOOL ok=[data writeToFile:join(_root,@"index.plist") options:NSDataWritingAtomic error:&e]; check(ok,e);
}
-(NSDictionary*)note:(int)i { return [_slots[i] isKindOfClass:NSDictionary.class]?_slots[i]:nil; }
-(NSString*)dir:(NSDictionary*)n { return join(join(_root,@"notes"),n[@"id"]); }
-(int)freeSlot { for(int i=0;i<9;i++) if(![self note:i]) return i; return -1; }
-(void)transaction:(void(^)(void))edit {
    NSMutableArray *before=[_slots mutableCopy], *oldTrash=[_trash mutableCopy];
    @try { edit(); [self save]; } @catch(NSException *e) { _slots=before; _trash=oldTrash; @throw; }
}
-(void)create:(int)i {
    if(i<0 || i>=9 || [self note:i]) fail(@"这个位置已占用");
    NSDictionary *n=@{@"id":uuid(),@"title":@"",@"summary":@"",@"color":@(i),@"created":NSDate.date,@"edited":NSDate.date};
    mkdirp(join([self dir:n],@"assets")); writeText(@"",join([self dir:n],@"note.md"));
    [self transaction:^{ self.slots[i]=n; }];
}
-(void)purge {
    NSMutableArray *expired=[NSMutableArray new];
    for(NSDictionary *r in _trash) if([r[@"expires"] timeIntervalSinceNow]<=0) [expired addObject:r];
    if(expired.count) [self transaction:^{ [self.trash removeObjectsInArray:expired]; }];
    for(NSDictionary *r in expired) [FM removeItemAtPath:[self dir:r[@"note"]] error:nil];
}
@end

@class Controller;
@interface Card : NSButton <NSDraggingSource>
@property(weak) Controller *owner;
@property int index;
@end
@interface Writer : NSTextView
@property(weak) Controller *owner;
@end
@interface Controller : NSObject <NSApplicationDelegate,NSWindowDelegate,NSTextViewDelegate,NSTextFieldDelegate,QLPreviewPanelDataSource,QLPreviewPanelDelegate>
@property(strong) Store *db;
@property(strong) NSWindow *window;
@property(strong) NSStackView *page;
@property(strong) NSTextField *heading,*stamp;
@property(strong) Writer *writer;
@property(strong) NSTimer *timer;
@property(strong) NSURL *previewURL;
@property int current;
@property BOOL dirty,list,choosing;
@property(copy) void (^pending)(int);
-(void)swap:(int)a with:(int)b;
-(void)addFiles:(NSArray<NSURL*>*)urls;
-(BOOL)insertBoard:(NSPasteboard*)pb;
-(void)openSlot:(int)i;
@end
@implementation Card {
    NSPoint down;
}
-(void)mouseDown:(NSEvent*)e {
    down=[self convertPoint:e.locationInWindow fromView:nil];
    while(YES) {
        NSEvent *next=[self.window nextEventMatchingMask:NSEventMaskLeftMouseUp|NSEventMaskLeftMouseDragged];
        if(next.type==NSEventTypeLeftMouseUp) { if(NSPointInRect([self convertPoint:next.locationInWindow fromView:nil],self.bounds)) [self performClick:nil]; return; }
        NSPoint p=[self convertPoint:next.locationInWindow fromView:nil];
        if(hypot(p.x-down.x,p.y-down.y)<5) continue;
        NSPasteboardItem *item=[NSPasteboardItem new]; [item setString:@(self.index).stringValue forType:@"com.yomoss.9notes.slot"];
        NSDraggingItem *drag=[[NSDraggingItem alloc] initWithPasteboardWriter:item];
        NSImage *im=[NSImage imageWithSize:self.bounds.size flipped:NO drawingHandler:^BOOL(NSRect r){ [self.layer renderInContext:NSGraphicsContext.currentContext.CGContext]; return YES; }];
        [drag setDraggingFrame:self.bounds contents:im]; [self beginDraggingSessionWithItems:@[drag] event:next source:self]; return;
    }
}
-(NSDragOperation)draggingSession:(NSDraggingSession*)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c { return NSDragOperationMove; }
-(NSDragOperation)draggingEntered:(id<NSDraggingInfo>)s { return s.draggingSource ? NSDragOperationMove:NSDragOperationNone; }
-(BOOL)performDragOperation:(id<NSDraggingInfo>)s { if(![s.draggingSource isKindOfClass:Card.class]) return NO; [self.owner swap:((Card*)s.draggingSource).index with:self.index]; return YES; }
-(void)drawRect:(NSRect)rect {
    NSDictionary *n=[_owner.db note:_index]; NSRect box=NSInsetRect(self.bounds,3,3);
    NSBezierPath *path=[NSBezierPath bezierPathWithRoundedRect:box xRadius:12 yRadius:12];
    [(n?color([n[@"color"] intValue]):NSColor.controlBackgroundColor) setFill]; [path fill];
    if(!n){ CGFloat dash[]={4,4}; [path setLineDash:dash count:2 phase:0]; [NSColor.separatorColor setStroke]; [path stroke]; }
    NSColor *ink=n?[NSColor colorWithWhite:.15 alpha:1]:NSColor.secondaryLabelColor;
    NSMutableParagraphStyle *style=[NSMutableParagraphStyle new]; style.lineBreakMode=NSLineBreakByTruncatingTail;
    void (^line)(NSString*,CGFloat,CGFloat,CGFloat,NSFont*)=^(NSString *s,CGFloat x,CGFloat y,CGFloat h,NSFont *font){
        [s drawInRect:NSMakeRect(x,y,MAX(1,box.size.width-x-12),h) withAttributes:@{NSFontAttributeName:font,NSForegroundColorAttributeName:ink,NSParagraphStyleAttributeName:style}];
    };
    BOOL compact=_owner.list; CGFloat y=compact?(box.size.height-18)/2:13;
    line([NSString stringWithFormat:@"%02d",_index+1],16,y,19,[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium]);
    NSString *title=n?([n[@"title"] length]?n[@"title"]:@"无标题"):@"＋ 新建笔记";
    line(title,compact?58:16,compact?y-2:39,26,[NSFont systemFontOfSize:compact?15:19 weight:NSFontWeightSemibold]);
    if(n && !compact){ line(n[@"summary"],16,70,MAX(0,box.size.height-105),[NSFont systemFontOfSize:14]); line(dateText(n[@"edited"]),16,box.size.height-23,18,[NSFont systemFontOfSize:11]); }
}
-(BOOL)isFlipped { return YES; }
@end
@implementation Writer
-(void)paste:(id)sender { if(![_owner insertBoard:NSPasteboard.generalPasteboard]) [self pasteAsPlainText:sender]; }
-(BOOL)performDragOperation:(id<NSDraggingInfo>)s { if([_owner insertBoard:s.draggingPasteboard]) return YES; return [super performDragOperation:s]; }
@end

static OSStatus hotkey(EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID key={0};
    if(GetEventParameter(event,kEventParamDirectObject,typeEventHotKeyID,NULL,sizeof(key),NULL,&key)==noErr && key.signature=='Nine' && key.id<9)
        [(__bridge Controller*)context openSlot:(int)key.id];
    return noErr;
}
static NSStackView *stack(BOOL vertical) {
    NSStackView *v=[NSStackView new]; v.orientation=vertical?NSUserInterfaceLayoutOrientationVertical:NSUserInterfaceLayoutOrientationHorizontal;
    v.spacing=10; return v;
}
static NSTextField *label(NSString *s) { return [NSTextField labelWithString:s]; }
@implementation Controller {
    EventHotKeyRef keys[9];
    EventHandlerRef handler;
    NSUInteger readingStart;
    NSMutableArray<NSNumber*> *readingHistory;
    NSPanel *reader;
    NSTextView *readingView;
    NSButton *previousPage, *nextPage;
    NSString *readingBody, *readingDir;
}
-(void)applicationDidFinishLaunching:(NSNotification*)n {
    _current=-1; NSString *support=[FM URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject.path;
    @try { _db=[[Store alloc] initAt:join(support,@"9Notes")]; [_db purge]; } @catch(NSException *e){ alert(e.reason); [NSApp terminate:nil]; return; }
    _window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,910,660) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskClosable|NSWindowStyleMaskMiniaturizable|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    _window.title=@"九条"; _window.minSize=NSMakeSize(700,530); _window.releasedWhenClosed=NO; _window.delegate=self;
    [_window center]; [_window setFrameAutosaveName:@"NineNotes"];
    NSMenu *main=[NSMenu new]; NSApp.mainMenu=main;
    NSMenu *app=[NSMenu new]; [main addItemWithTitle:@"九条" action:nil keyEquivalent:@""].submenu=app;
    [app addItemWithTitle:@"设置…" action:@selector(settings) keyEquivalent:@","].target=self;
    [app addItemWithTitle:@"退出九条" action:@selector(terminate:) keyEquivalent:@"q"];
    NSMenu *file=[NSMenu new]; [main addItemWithTitle:@"笔记" action:nil keyEquivalent:@""].submenu=file;
    [file addItemWithTitle:@"新建笔记" action:@selector(newNote) keyEquivalent:@"n"].target=self;
    [file addItemWithTitle:@"返回白板" action:@selector(home) keyEquivalent:@"1"].target=self;
    [file addItemWithTitle:@"关闭窗口" action:@selector(performClose:) keyEquivalent:@"w"];
    NSMenu *edit=[NSMenu new]; [main addItemWithTitle:@"编辑" action:nil keyEquivalent:@""].submenu=edit;
    NSArray *titles=@[@"撤销",@"重做",@"剪切",@"拷贝",@"粘贴",@"全选"];
    NSArray *actions=@[@"undo:",@"redo:",@"cut:",@"copy:",@"paste:",@"selectAll:"];
    NSArray *shortcuts=@[@"z",@"Z",@"x",@"c",@"v",@"a"];
    for(int i=0;i<6;i++) [edit addItemWithTitle:titles[i] action:NSSelectorFromString(actions[i]) keyEquivalent:shortcuts[i]];
    NSApp.servicesProvider=self; NSUpdateDynamicServices();
    EventTypeSpec type={kEventClassKeyboard,kEventHotKeyPressed};
    InstallApplicationEventHandler(hotkey,1,&type,(__bridge void*)self,&handler);
    UInt32 codes[]={kVK_ANSI_1,kVK_ANSI_2,kVK_ANSI_3,kVK_ANSI_4,kVK_ANSI_5,kVK_ANSI_6,kVK_ANSI_7,kVK_ANSI_8,kVK_ANSI_9};
    NSMutableArray *conflicts=[NSMutableArray new];
    for(int i=0;i<9;i++){ EventHotKeyID ident={'Nine',(UInt32)i}; if(RegisterEventHotKey(codes[i],cmdKey|optionKey,ident,GetApplicationEventTarget(),0,&keys[i])!=noErr) [conflicts addObject:@(i+1).stringValue]; }
    [self home]; [self show];
    if(conflicts.count) alert([@"以下快捷键已被占用：⌥⌘ " stringByAppendingString:[conflicts componentsJoinedByString:@"、"]]);
    [NSTimer scheduledTimerWithTimeInterval:3600 repeats:YES block:^(NSTimer *t){ @try{ [self.db purge]; } @catch(NSException *e){ NSLog(@"%@",e.reason); } }];
}
-(void)show { [NSApp activateIgnoringOtherApps:YES]; [_window makeKeyAndOrderFront:nil]; }
-(BOOL)applicationShouldHandleReopen:(NSApplication*)app hasVisibleWindows:(BOOL)visible { [self show]; return NO; }
-(BOOL)save {
    if(!_dirty || _current<0) return YES;
    @try {
        NSMutableDictionary *n=[[_db note:_current] mutableCopy];
        writeText(_writer.string,join([_db dir:n],@"note.md"));
        n[@"title"]=_heading.stringValue; n[@"summary"]=[_writer.string substringToIndex:MIN((NSUInteger)250,_writer.string.length)];
        n[@"edited"]=NSDate.date; [_db transaction:^{self.db.slots[self.current]=n;}];
        _dirty=NO; _stamp.stringValue=dateText(n[@"edited"]); return YES;
    } @catch(NSException *e){ alert(e.reason); return NO; }
}
-(void)changed {
    _dirty=YES; _stamp.stringValue=@"保存中…"; [_timer invalidate];
    _timer=[NSTimer scheduledTimerWithTimeInterval:.45 repeats:NO block:^(NSTimer *t){ [self save]; }];
}
-(void)textDidChange:(NSNotification*)n { [self changed]; }
-(void)controlTextDidChange:(NSNotification*)n { [self changed]; }
-(NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication*)app { return [self save]?NSTerminateNow:NSTerminateCancel; }
-(BOOL)windowShouldClose:(NSWindow*)w { if(![self save]) return NO; [self home]; return YES; }
-(void)reset {
    [_timer invalidate]; _writer=nil; _heading=nil; _current=-1;
    NSView *root=[NSView new]; _window.contentView=root; _page=stack(YES); _page.translatesAutoresizingMaskIntoConstraints=NO;
    [root addSubview:_page]; [NSLayoutConstraint activateConstraints:@[[_page.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:18],[_page.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-18],[_page.topAnchor constraintEqualToAnchor:root.topAnchor constant:16],[_page.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-16]]];
    _page.alignment=NSLayoutAttributeLeading;
}
-(void)row:(NSView*)v { [_page addArrangedSubview:v]; [v.widthAnchor constraintEqualToAnchor:_page.widthAnchor].active=YES; }
-(NSButton*)button:(NSString*)s action:(SEL)sel { return [NSButton buttonWithTitle:s target:self action:sel]; }
-(void)home { if(![self save]) return; _pending=nil; _choosing=NO; [self board]; }
-(void)toggle { _list=!_list; [self board]; }
-(void)board {
    [self reset]; NSStackView *bar=stack(NO); [self row:bar]; int count=0;
    for(int i=0;i<9;i++) if([_db note:i]) count++;
    NSString *s=_choosing?@"选一条腾出位置":@"九条";
    NSTextField *title=label([NSString stringWithFormat:@"%@    %d / 9",s,count]); title.font=[NSFont systemFontOfSize:22 weight:NSFontWeightSemibold]; [bar addArrangedSubview:title];
    [bar addArrangedSubview:[NSView new]];
    if(_choosing) [bar addArrangedSubview:[self button:@"取消" action:@selector(home)]];
    else { [bar addArrangedSubview:[self button:_list?@"白板":@"列表" action:@selector(toggle)]]; [bar addArrangedSubview:[self button:@"设置" action:@selector(settings)]]; [bar addArrangedSubview:[self button:@"新建" action:@selector(newNote)]]; }
    NSStackView *grid=stack(YES); grid.distribution=NSStackViewDistributionFillEqually; [self row:grid];
    int cols=_list?1:3;
    for(int r=0;r<9/cols;r++) {
        NSStackView *line=stack(NO); line.distribution=NSStackViewDistributionFillEqually; [grid addArrangedSubview:line];
        [line.widthAnchor constraintEqualToAnchor:grid.widthAnchor].active=YES;
        for(int c=0;c<cols;c++){ int i=r*cols+c; Card *b=[Card new]; b.owner=self; b.index=i; b.target=self; b.action=@selector(card:); b.bordered=NO;
            [b setAccessibilityLabel:[NSString stringWithFormat:@"第 %d 格，%@",i+1,[_db note:i][@"title"]?:@"空位"]]; [b registerForDraggedTypes:@[@"com.yomoss.9notes.slot"]]; [line addArrangedSubview:b]; [b.heightAnchor constraintEqualToAnchor:line.heightAnchor].active=YES; }
    }
}
-(void)swap:(int)a with:(int)b { if(_choosing || a==b) return; @try { [_db transaction:^{[self.db.slots exchangeObjectAtIndex:a withObjectAtIndex:b];}]; [self board]; } @catch(NSException *e){alert(e.reason);} }
-(void)card:(Card*)c { if(_choosing) [self editor:c.index]; else [self openSlot:c.index]; }
-(void)makeRoom:(void(^)(int))action {
    if(![self save]) return; int i=[_db freeSlot]; if(i>=0){ action(i); return; }
    _pending=action; _choosing=YES; [self board];
}
-(void)newNote { [self makeRoom:^(int i){ [self openSlot:i]; }]; }
-(void)openSlot:(int)i {
    if(reader)[self closeReader];
    if(![self save]) return; _choosing=NO; _pending=nil;
    @try { if(![_db note:i]) [_db create:i]; [self editor:i]; [self show]; } @catch(NSException *e){alert(e.reason);}
}
-(void)back { if(![self save]) return; if(_choosing) [self board]; else [self home]; }
-(void)editor:(int)i {
    NSDictionary *n=[_db note:i]; NSString *body;
    @try { body=readText(join([_db dir:n],@"note.md")); } @catch(NSException *e){alert(e.reason);return;}
    [self reset]; _current=i; NSStackView *bar=stack(NO); [self row:bar];
    [bar addArrangedSubview:[self button:_choosing?@"‹ 取舍":@"‹ 九条" action:@selector(back)]];
    [bar addArrangedSubview:label([NSString stringWithFormat:@"第 %d 条 / 9",i+1])]; [bar addArrangedSubview:[NSView new]]; _stamp=label(dateText(n[@"edited"])); [bar addArrangedSubview:_stamp];
    [bar addArrangedSubview:[self button:@"迁出…" action:@selector(migrate)]]; [bar addArrangedSubview:[self button:@"删除…" action:@selector(removeNote)]];
    _heading=[NSTextField textFieldWithString:n[@"title"]]; _heading.font=[NSFont systemFontOfSize:26 weight:NSFontWeightSemibold]; _heading.placeholderString=@"标题"; _heading.delegate=self; _heading.editable=!_choosing; [self row:_heading];
    NSScrollView *scroll=[NSScrollView new]; scroll.hasVerticalScroller=YES; scroll.autohidesScrollers=YES;
    _writer=[[Writer alloc] initWithFrame:NSMakeRect(0,0,650,300)]; _writer.owner=self; _writer.richText=NO; _writer.editable=!_choosing; _writer.allowsUndo=YES;
    _writer.backgroundColor=color([n[@"color"] intValue]); _writer.textColor=[NSColor colorWithWhite:.13 alpha:1]; _writer.insertionPointColor=_writer.textColor;
    _writer.textContainerInset=NSMakeSize(18,18); _writer.font=[NSFont systemFontOfSize:16]; _writer.string=body;
    _writer.verticallyResizable=YES; _writer.horizontallyResizable=NO; _writer.autoresizingMask=NSViewWidthSizable;
    _writer.textContainer.containerSize=NSMakeSize(650,CGFLOAT_MAX); _writer.textContainer.widthTracksTextView=YES; _writer.layoutManager.allowsNonContiguousLayout=YES;
    _writer.delegate=self; scroll.documentView=_writer; [self row:scroll];
    NSStackView *tools=stack(NO); [self row:tools];
    if(!_choosing) [tools addArrangedSubview:[self button:@"添加附件…" action:@selector(attach)]];
    [tools addArrangedSubview:[self button:@"预览附件…" action:@selector(preview)]];
    [tools addArrangedSubview:[self button:@"打开链接…" action:@selector(links)]];
    [tools addArrangedSubview:[self button:@"阅读 Markdown" action:@selector(readMarkdown)]];
    [_window makeFirstResponder:_writer];
}
-(void)readMarkdown {
    if(![self save]) return;
    readingBody=[_writer.string copy]; readingDir=[_db dir:[_db note:_current]];
    readingStart=0; readingHistory=[NSMutableArray new];
    reader=[[NSPanel alloc] initWithContentRect:NSMakeRect(0,0,680,510) styleMask:NSWindowStyleMaskTitled|NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:NO];
    reader.title=_heading.stringValue.length?_heading.stringValue:@"阅读笔记";
    NSStackView *layout=stack(YES); reader.contentView=layout; layout.edgeInsets=NSEdgeInsetsMake(14,16,14,16);
    NSScrollView *scroll=[NSScrollView new]; scroll.hasVerticalScroller=YES;
    readingView=[[NSTextView alloc] initWithFrame:NSMakeRect(0,0,610,100)];
    readingView.editable=NO; readingView.delegate=self; readingView.autoresizingMask=NSViewWidthSizable; readingView.textContainer.widthTracksTextView=YES;
    [layout addArrangedSubview:scroll]; [scroll.widthAnchor constraintEqualToAnchor:layout.widthAnchor constant:-32].active=YES; scroll.documentView=readingView;
    NSStackView *toolbar=stack(NO); previousPage=[self button:@"上一页" action:@selector(previousReadingPage)]; nextPage=[self button:@"下一页" action:@selector(nextReadingPage)];
    for(NSButton *b in @[previousPage,nextPage,[self button:@"完成" action:@selector(closeReader)]]) [toolbar addArrangedSubview:b];
    [layout addArrangedSubview:toolbar]; [self renderPage]; [_window beginSheet:reader completionHandler:nil];
}
-(void)closeReader { [_window endSheet:reader]; [reader orderOut:nil]; reader=nil; readingView=nil; readingBody=nil; readingDir=nil; readingHistory=nil; }
-(NSUInteger)pageEnd {
    NSUInteger length=MIN((NSUInteger)12000,readingBody.length-readingStart);
    if(readingStart+length==readingBody.length)return readingBody.length;
    NSRange newline=[readingBody rangeOfString:@"\n" options:NSBackwardsSearch range:NSMakeRange(readingStart,length)];
    if(newline.location!=NSNotFound)return NSMaxRange(newline);
    return NSMaxRange([readingBody rangeOfComposedCharacterSequenceAtIndex:readingStart+length-1]);
}
-(void)previousReadingPage { if(!readingHistory.count)return; readingStart=readingHistory.lastObject.unsignedIntegerValue; [readingHistory removeLastObject]; [self renderPage]; }
-(void)nextReadingPage { NSUInteger end=[self pageEnd]; if(end>=readingBody.length)return; [readingHistory addObject:@(readingStart)]; readingStart=end; [self renderPage]; }
-(void)renderPage {
    NSUInteger end=[self pageEnd]; NSString *chunk=[readingBody substringWithRange:NSMakeRange(readingStart,end-readingStart)];
    NSMutableAttributedString *page=[NSMutableAttributedString new];
    NSURL *base=[NSURL fileURLWithPath:readingDir isDirectory:YES]; __block NSUInteger thumbs=0;
    [chunk enumerateLinesUsingBlock:^(NSString *line, BOOL *stop){
        NSString *content=line; NSUInteger level=0;
        while(level<line.length && level<6 && [line characterAtIndex:level]=='#')level++;
        if(level && level<line.length && [line characterAtIndex:level]==' ')content=[line substringFromIndex:level+1]; else level=0;
        for(NSArray *pair in @[@[@"- [ ] ",@"☐ "],@[@"- [x] ",@"☑ "],@[@"- ",@"• "],@[@"* ",@"• "]]) if([content hasPrefix:pair[0]]){content=[pair[1] stringByAppendingString:[content substringFromIndex:[pair[0] length]]];break;}
        NSRange marker=[content rangeOfString:@"](assets/"]; BOOL asset=marker.location!=NSNotFound && [content hasSuffix:@")"] && ([content hasPrefix:@"!["] || [content hasPrefix:@"["]);
        if(asset){
            NSUInteger start=NSMaxRange(marker); NSString *name=[[content substringWithRange:NSMakeRange(start,content.length-start-1)] stringByRemovingPercentEncoding];
            if(name.length && [name isEqual:name.lastPathComponent] && ![name isEqual:@".."] && ![name isEqual:@"."]){
                NSURL *file=[NSURL fileURLWithPath:join(join(self->readingDir,@"assets"),name)];
                if([content hasPrefix:@"!["] && thumbs<6){
                    CGImageSourceRef src=CGImageSourceCreateWithURL((__bridge CFURLRef)file,NULL);
                    CGImageRef cg=src?CGImageSourceCreateThumbnailAtIndex(src,0,(__bridge CFDictionaryRef)@{(__bridge NSString*)kCGImageSourceCreateThumbnailFromImageAlways:@YES,(__bridge NSString*)kCGImageSourceCreateThumbnailWithTransform:@YES,(__bridge NSString*)kCGImageSourceThumbnailMaxPixelSize:@600}):NULL;
                    if(cg){ NSTextAttachment *att=[NSTextAttachment new]; att.image=[[NSImage alloc] initWithCGImage:cg size:NSZeroSize]; CGFloat scale=MIN(1,MIN(450./CGImageGetWidth(cg),220./CGImageGetHeight(cg))); att.bounds=NSMakeRect(0,0,CGImageGetWidth(cg)*scale,CGImageGetHeight(cg)*scale);
                        [page appendAttributedString:[NSAttributedString attributedStringWithAttachment:att]]; [page appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]]; CGImageRelease(cg); thumbs++; }
                    if(src)CFRelease(src);
                }
                [page appendAttributedString:[[NSAttributedString alloc] initWithString:[name stringByAppendingString:@"\n"] attributes:@{NSLinkAttributeName:file}]]; return;
            }
        }
        NSAttributedString *parsed=[[NSAttributedString alloc] initWithMarkdownString:content options:nil baseURL:base error:nil];
        NSMutableAttributedString *row=parsed?[parsed mutableCopy]:[[NSMutableAttributedString alloc] initWithString:content];
        if(level)[row addAttribute:NSFontAttributeName value:[NSFont boldSystemFontOfSize:MAX(16,26-(int)level*2)] range:NSMakeRange(0,row.length)];
        [page appendAttributedString:row]; [page appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n"]];
    }];
    [readingView.textStorage setAttributedString:page]; [readingView scrollRangeToVisible:NSMakeRange(0,0)]; previousPage.enabled=readingHistory.count>0; nextPage.enabled=end<readingBody.length;
}
-(BOOL)textView:(NSTextView*)view clickedOnLink:(id)link atIndex:(NSUInteger)index {
    NSURL *u=[link isKindOfClass:NSURL.class]?link:[NSURL URLWithString:[link description]];
    if(u.isFileURL){NSString *assets=[join(readingDir,@"assets") stringByStandardizingPath]; if([u.path.stringByStandardizingPath.stringByDeletingLastPathComponent isEqual:assets]) [self quickLook:u];}
    else if([@[@"http",@"https",@"mailto"] containsObject:u.scheme.lowercaseString]) [NSWorkspace.sharedWorkspace openURL:u];
    return YES;
}
-(void)quickLook:(NSURL*)u { _previewURL=u; QLPreviewPanel *p=[QLPreviewPanel sharedPreviewPanel]; p.dataSource=self; p.delegate=self; [p reloadData]; [p makeKeyAndOrderFront:nil]; }
-(NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel*)p { return _previewURL?1:0; }
-(id<QLPreviewItem>)previewPanel:(QLPreviewPanel*)p previewItemAtIndex:(NSInteger)i { return _previewURL; }
-(NSInteger)pick:(NSArray*)items title:(NSString*)s {
    if(!items.count){ alert(@"暂无可选内容"); return -1; }
    NSAlert *a=[NSAlert new]; a.messageText=s; NSPopUpButton *p=[[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,360,28) pullsDown:NO]; [p addItemsWithTitles:items]; a.accessoryView=p; [a addButtonWithTitle:@"确定"]; [a addButtonWithTitle:@"取消"];
    return [a runModal]==NSAlertFirstButtonReturn?p.indexOfSelectedItem:-1;
}
-(void)links {
    NSDataDetector *d=[NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil]; NSString *s=_writer.string;
    NSMutableArray *urls=[NSMutableArray new]; for(NSTextCheckingResult *r in [d matchesInString:s options:0 range:NSMakeRange(0,s.length)]) if([@[@"http",@"https"] containsObject:r.URL.scheme.lowercaseString]) [urls addObject:r.URL.absoluteString];
    NSInteger i=[self pick:urls title:@"打开网络链接"]; if(i>=0) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:urls[i]]];
}
-(void)preview {
    NSString *assets=join([_db dir:[_db note:_current]],@"assets"); NSArray *files=[[FM contentsOfDirectoryAtPath:assets error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    NSInteger i=[self pick:files title:@"预览附件"]; if(i>=0) [self quickLook:[NSURL fileURLWithPath:join(assets,files[i])]];
}
-(void)attach { NSOpenPanel *p=[NSOpenPanel openPanel]; p.allowsMultipleSelection=YES; if([p runModal]==NSModalResponseOK) [self addFiles:p.URLs]; }
-(void)insertAttachment:(NSString*)name {
    NSString *safe=[name stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet];
    NSString *caption=[[name stringByReplacingOccurrencesOfString:@"[" withString:@"("] stringByReplacingOccurrencesOfString:@"]" withString:@")"];
    BOOL image=[@[@"jpg",@"jpeg",@"png",@"heic",@"gif",@"webp",@"tiff"] containsObject:name.pathExtension.lowercaseString];
    [_writer insertText:[NSString stringWithFormat:@"\n%@[%@](assets/%@)\n",image?@"!":@"",caption,safe] replacementRange:_writer.selectedRange]; [self changed];
}
-(void)addFiles:(NSArray<NSURL*>*)urls {
    if(_choosing || _current<0) return;
    @try { NSString *assets=join([_db dir:[_db note:_current]],@"assets");
        for(NSURL *u in urls){ NSNumber *regular=nil; [u getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil]; if(!regular.boolValue) fail(@"请选择普通文件。");
            NSString *name=u.lastPathComponent; if([FM fileExistsAtPath:join(assets,name)]) name=[NSString stringWithFormat:@"%@-%@",uuid(),name];
            copyFile(u.path,join(assets,name)); [self insertAttachment:name]; }
        [self save];
    } @catch(NSException *e){alert(e.reason);}
}
-(BOOL)insertBoard:(NSPasteboard*)pb {
    if(_choosing || _current<0) return NO;
    NSArray *files=[pb readObjectsForClasses:@[NSURL.class] options:@{NSPasteboardURLReadingFileURLsOnlyKey:@YES}];
    if(files.count){ [self addFiles:files]; return YES; }
    for(NSString *type in @[NSPasteboardTypePNG,NSPasteboardTypeTIFF]){
        NSData *d=[pb dataForType:type]; if(!d) continue;
        NSString *name=[uuid() stringByAppendingPathExtension:[type isEqual:NSPasteboardTypePNG]?@"png":@"tiff"];
        NSError *e=nil; if([d writeToFile:join(join([_db dir:[_db note:_current]],@"assets"),name) options:NSDataWritingAtomic error:&e]) [self insertAttachment:name]; else alert(e.localizedDescription);
        return YES;
    } return NO;
}
-(void)collect:(NSPasteboard*)pb userData:(NSString*)unused error:(NSString**)error {
    if(![self save]) { if(error)*error=@"请先保存当前笔记。"; return; }
    int i=(int)[UD integerForKey:@"captureSlot"]; if(i<0 || i>8)i=0;
    [self openSlot:i]; if(_current!=i){ if(error)*error=@"无法打开收集目标。";return; }
    _writer.selectedRange=NSMakeRange(_writer.string.length,0);
    if(![self insertBoard:pb]) { NSString *text=[pb stringForType:NSPasteboardTypeString]?:[pb stringForType:NSPasteboardTypeURL]; if(!text){if(error)*error=@"没有可收集的内容。";return;}
        [_writer insertText:[NSString stringWithFormat:@"%@%@",_writer.string.length?@"\n\n":@"",text] replacementRange:_writer.selectedRange]; [self changed]; }
    if(![self save] && error)*error=@"收集内容未能保存。";
}
-(void)finished:(int)i {
    void (^next)(int)=[_pending copy]; _pending=nil; _choosing=NO; [self home]; if(next) next(i);
}
-(void)removeNote {
    if(![self save])return; if(ask(@"删除这条笔记？",@"30 天内可从设置恢复。",@[@"取消",@"删除"])!=1)return;
    int i=_current; NSDictionary *n=[_db note:i]; @try {
        [_db transaction:^{ [self.db.trash addObject:@{@"note":n,@"slot":@(i),@"expires":[NSDate dateWithTimeIntervalSinceNow:30*86400]}]; self.db.slots[i]=@""; }];
        [self finished:i];
    } @catch(NSException *e){alert(e.reason);}
}
-(NSString*)folder:(NSString*)prompt {
    NSOpenPanel *p=[NSOpenPanel openPanel]; p.prompt=prompt; p.canChooseFiles=NO; p.canChooseDirectories=YES; p.canCreateDirectories=YES;
    return [p runModal]==NSModalResponseOK?p.URL.path:nil;
}
-(void)migrate {
    if(![self save])return; NSDictionary *n=[_db note:_current]; NSString *dir=[_db dir:n];
    NSArray *assets=[FM contentsOfDirectoryAtPath:join(dir,@"assets") error:nil];
    if(ask(@"迁出这条笔记？",[NSString stringWithFormat:@"%@\n%@\n附件：%@\n\n将 Markdown 和附件保存到所选文件夹，成功后腾出此格。",n[@"title"],n[@"summary"],[assets componentsJoinedByString:@"、"]],@[@"选择目录…",@"取消"])!=0)return;
    NSString *dest=[self folder:@"迁出到这里"]; if(!dest)return;
    NSString *name=[n[@"title"] length]?n[@"title"]:@"九条笔记"; name=[[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\n"]] componentsJoinedByString:@"-"];
    NSString *target=join(dest,[NSString stringWithFormat:@"%@-%@",[name substringToIndex:MIN(name.length,60)],uuid()]);
    NSString *stage=join(dest,[@"." stringByAppendingString:uuid()]);
    @try { copyFile(dir,stage); NSString *md=join(stage,@"note.md"); writeText([NSString stringWithFormat:@"# %@\n\n%@",n[@"title"],readText(md)],md); moveFile(stage,target);
        int i=_current; [_db transaction:^{self.db.slots[i]=@"";}]; [FM removeItemAtPath:dir error:nil]; [self finished:i]; [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:target]]];
    } @catch(NSException *e){[FM removeItemAtPath:stage error:nil];alert(e.reason);}
}
-(void)settings {
    if(![self save])return; _pending=nil; _choosing=NO; [self reset];
    NSStackView *bar=stack(NO); [self row:bar]; [bar addArrangedSubview:[self button:@"‹ 九条" action:@selector(home)]]; [bar addArrangedSubview:label(@"设置")];
    [_page addArrangedSubview:label(@"快速收集的默认位置")];
    NSPopUpButton *pop=[NSPopUpButton new];
    for(int i=0;i<9;i++) [pop addItemWithTitle:[NSString stringWithFormat:@"%d · %@",i+1,[_db note:i][@"title"]?:@"空位"]];
    [pop selectItemAtIndex:[UD integerForKey:@"captureSlot"]]; pop.target=self; pop.action=@selector(slotChanged:); [_page addArrangedSubview:pop];
    [_page addArrangedSubview:[self button:@"安装 PopClip 插件…" action:@selector(plugin)]];
    [_page addArrangedSubview:label(@"选中文字或文件后，可从 macOS 右键菜单的「服务」收集到九条。")];
    [_page addArrangedSubview:[self button:@"导出全部笔记…" action:@selector(backup)]];
    [_page addArrangedSubview:[self button:@"从备份导入…" action:@selector(importBackup)]];
    [_page addArrangedSubview:[self button:@"恢复已删除的笔记…" action:@selector(recover)]];
    [_page addArrangedSubview:label(@"笔记和附件存储于本机。删除的笔记保留 30 天。")]; [_page addArrangedSubview:[NSView new]];
}
-(void)slotChanged:(NSPopUpButton*)p { [UD setInteger:p.indexOfSelectedItem forKey:@"captureSlot"]; }
-(void)plugin {
    NSURL *url=[NSBundle.mainBundle URLForResource:@"9Notes" withExtension:@"popclipext"];
    if(!url || ![NSWorkspace.sharedWorkspace openURL:url]) alert(@"请先安装 PopClip，然后再安装插件。");
}
-(void)recover {
    @try{ [_db purge]; } @catch(NSException *e){alert(e.reason);return;}
    NSMutableArray *names=[NSMutableArray new]; for(NSDictionary *r in _db.trash) [names addObject:[NSString stringWithFormat:@"%@ · %@ 到期",r[@"note"][@"title"],dateText(r[@"expires"])]];
    NSInteger j=[self pick:names title:@"恢复笔记"]; if(j<0)return; NSDictionary *r=_db.trash[j];
    [self makeRoom:^(int slot){
        @try { if(![self.db.trash containsObject:r] || [r[@"expires"] timeIntervalSinceNow]<=0) fail(@"恢复期限已过");
            int original=[r[@"slot"] intValue]; int i=[self.db note:original]?slot:original;
            [self.db transaction:^{self.db.slots[i]=r[@"note"]; [self.db.trash removeObject:r];}]; [self openSlot:i];
        } @catch(NSException *e){alert(e.reason);}
    }];
}
-(void)backup {
    NSString *dest=[self folder:@"保存备份"]; if(!dest)return; NSString *token=uuid(), *stage=join(dest,[@"." stringByAppendingString:token]);
    @try { mkdirp(stage); NSMutableArray *entries=[NSMutableArray new];
        for(int i=0;i<9;i++){ NSDictionary *n=[_db note:i]; if(!n)continue; NSMutableDictionary *item=[n mutableCopy];
            item[@"slot"]=@(i); item[@"created"]=@([n[@"created"] timeIntervalSince1970]); item[@"edited"]=@([n[@"edited"] timeIntervalSince1970]); [entries addObject:item]; copyFile([_db dir:n],join(stage,n[@"id"])); }
        NSData *data=[NSJSONSerialization dataWithJSONObject:@{@"version":@1,@"notes":entries} options:NSJSONWritingPrettyPrinted error:nil];
        NSError *e=nil; BOOL ok=[data writeToFile:join(stage,@"manifest.json") options:NSDataWritingAtomic error:&e]; check(ok,e);
        NSString *target=join(dest,[@"9Notes-" stringByAppendingString:token]); moveFile(stage,target); [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:target]]];
    } @catch(NSException *e){[FM removeItemAtPath:stage error:nil];alert(e.reason);}
}
-(void)importEntries:(NSArray*)entries index:(NSUInteger)idx base:(NSString*)base {
    if(idx==entries.count){ [self home]; return; } NSDictionary *entry=entries[idx];
    [self makeRoom:^(int vacant){ NSString *dir=nil;
        @try {
            int original=[entry[@"slot"] intValue], i=[self.db note:original]?vacant:original;
            NSMutableDictionary *n=[entry mutableCopy]; NSString *src=join(base,n[@"id"]); n[@"id"]=uuid(); dir=[self.db dir:n];
            mkdirp(join(dir,@"assets")); copyFile(join(src,@"note.md"),join(dir,@"note.md"));
            for(NSString *name in [FM contentsOfDirectoryAtPath:join(src,@"assets") error:nil]) copyFile(join(join(src,@"assets"),name),join(join(dir,@"assets"),name));
            NSString *body=readText(join(dir,@"note.md")); n[@"summary"]=[body substringToIndex:MIN((NSUInteger)250,body.length)];
            for(NSString *key in @[@"created",@"edited"]) n[key]=[NSDate dateWithTimeIntervalSince1970:[n[key] doubleValue]];
            [self.db transaction:^{ self.db.slots[i]=n; }]; dir=nil;
            dispatch_async(dispatch_get_main_queue(), ^{[self importEntries:entries index:idx+1 base:base];});
        } @catch(NSException *e){if(dir)[FM removeItemAtPath:dir error:nil];alert(e.reason);}
    }];
}
-(void)importBackup {
    NSString *base=[self folder:@"选择备份目录"]; if(!base)return;
    @try { NSData *data=[NSData dataWithContentsOfFile:join(base,@"manifest.json")]; if(!data)fail(@"找不到 manifest.json");
        NSDictionary *manifest=[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]; NSArray *entries=manifest[@"notes"];
        if(![entries isKindOfClass:NSArray.class] || ![manifest[@"version"] isEqual:@1])fail(@"不支持的备份格式");
        for(NSDictionary *e in entries){
            if(![e[@"id"] isKindOfClass:NSString.class] || ![[NSUUID alloc] initWithUUIDString:e[@"id"]] || ![e[@"title"] isKindOfClass:NSString.class]) fail(@"无效的笔记元数据");
            for(NSString *key in @[@"slot",@"color",@"created",@"edited"]) if(![e[key] isKindOfClass:NSNumber.class])fail(@"缺少数值元数据");
            for(NSString *key in @[@"slot",@"color"]) if([e[key] integerValue]<0 || [e[key] integerValue]>8)fail(@"无效的位置或颜色");
            NSString *dir=join(base,e[@"id"]), *assets=join(dir,@"assets");
            for(NSString *folder in @[dir,assets]) if(![[FM attributesOfItemAtPath:folder error:nil][NSFileType] isEqual:NSFileTypeDirectory])fail(@"无效的笔记目录");
            NSError *err=nil; NSArray *names=[FM contentsOfDirectoryAtPath:assets error:&err]; check(names!=nil,err);
            NSMutableArray *paths=[NSMutableArray arrayWithObject:join(dir,@"note.md")]; for(NSString *name in names) [paths addObject:join(assets,name)];
            for(NSString *p in paths) if(![[FM attributesOfItemAtPath:p error:nil][NSFileType] isEqual:NSFileTypeRegular]) fail(@"无效的备份文件");
        }
        if(ask(@"合并这份备份？",[NSString stringWithFormat:@"共 %lu 条，将依次导入。满九条时可选择迁出或删除；取消会保留此前已导入的条目。",(unsigned long)entries.count],@[@"导入",@"取消"])==0) [self importEntries:entries index:0 base:base];
    } @catch(NSException *e){alert(e.reason);}
}
-(int)testEditorAt:(Store*)store {
    self.db=store; _current=-1;
    _window=[[NSWindow alloc] initWithContentRect:NSMakeRect(0,0,900,650) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    [self board]; [_window.contentView layoutSubtreeIfNeeded]; [self editor:0];
    _heading.stringValue=@"图文测试"; NSString *line=@"# 计划\n- [ ] **核对** [链接](https://example.com)\n";
    NSMutableString *body=[NSMutableString new]; for(int i=0;i<9000;i++) [body appendString:line];
    _writer.string=body; [self changed]; if(![self save])return 10;
    [self readMarkdown]; if(!nextPage.enabled || ![readingView.string containsString:@"计划"])return 11;
    [self nextReadingPage]; if(!previousPage.enabled)return 12; [self previousReadingPage]; [self closeReader];
    NSURL *file=[NSURL fileURLWithPath:join(store.root,@"示例.txt")]; writeText(@"附件",file.path); _writer.selectedRange=NSMakeRange(_writer.string.length,0);
    [self addFiles:@[file]]; NSString *dir=[store dir:[store note:0]];
    if(![readText(join(dir,@"note.md")) containsString:@"](assets/"] || ![FM fileExistsAtPath:join(dir,@"assets/示例.txt")])return 13;
    [self home]; if(_writer || _current!=-1)return 14;
    [self newNote]; if(!_choosing || [store freeSlot]!=-1)return 15; [self home]; return 0;
}
@end
static int selfTest(void) {
    NSString *root=join(NSTemporaryDirectory(),uuid());
    @try {
        Store *s=[[Store alloc] initAt:root]; for(int i=0;i<9;i++) [s create:i]; if([s freeSlot]!=-1) return 1;
        BOOL rejected=NO; @try{ [s create:3]; } @catch(NSException *e){rejected=YES;} if(!rejected)return 2;
        Store *other=[[Store alloc] initAt:root]; if([other freeSlot]!=-1)return 3;
        [NSApplication sharedApplication]; int result=[[Controller new] testEditorAt:other]; if(result)return result;
        NSDictionary *n=[other note:4]; [other transaction:^{other.slots[4]=@""; [other.trash addObject:@{@"note":n,@"slot":@4,@"expires":NSDate.distantPast}];}]; [other purge]; if(other.trash.count || [FM fileExistsAtPath:[other dir:n]])return 4;
        return [other freeSlot]==4?0:5;
    } @finally { [FM removeItemAtPath:root error:nil]; }
}
int main(int argc,const char **argv) {
    @autoreleasepool {
        if(argc==2 && !strcmp(argv[1],"--self-test"))return selfTest();
        NSApplication *app=[NSApplication sharedApplication]; [app setActivationPolicy:NSApplicationActivationPolicyRegular];
        Controller *delegate=[Controller new]; app.delegate=delegate; [app run]; (void)delegate.window;
    } return 0;
}
