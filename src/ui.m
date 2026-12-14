#import <AppKit/AppKit.h>
#import <malloc/malloc.h>
#import "ui.h"

static NSColor *MSColor(NSUInteger rgb) {
    return [NSColor colorWithRed:((rgb >> 16) & 0xff) / 255.0
                           green:((rgb >> 8) & 0xff) / 255.0
                            blue:(rgb & 0xff) / 255.0
                           alpha:1.0];
}

static void MSReleaseUnusedMemory(void) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        malloc_zone_pressure_relief(NULL, 0);
    });
}

static NSTextField *MSLabel(NSString *text, NSFont *font, NSColor *color) {
    NSTextField *label = [NSTextField labelWithString:text ?: @""];
    label.font = font;
    label.textColor = color;
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

static NSString *MSFormatBytes(unsigned long long bytes) {
    const double gibibyte = 1024.0 * 1024.0 * 1024.0;
    const double mebibyte = 1024.0 * 1024.0;
    if (bytes >= (unsigned long long)gibibyte) {
        return [NSString stringWithFormat:@"%.2f GB", bytes / gibibyte];
    }
    return [NSString stringWithFormat:@"%.0f MB", bytes / mebibyte];
}

static void MSStyleButton(NSButton *button, NSColor *accent) {
    button.bordered = NO;
    button.wantsLayer = YES;
    button.layer.cornerRadius = 6.0;
    button.layer.backgroundColor = [accent colorWithAlphaComponent:0.12].CGColor;
    button.layer.borderColor = [accent colorWithAlphaComponent:0.45].CGColor;
    button.layer.borderWidth = 1.0;
    button.attributedTitle =
        [[NSAttributedString alloc] initWithString:button.title
                                        attributes:@{
                                            NSForegroundColorAttributeName : accent,
                                            NSFontAttributeName :
                                                [NSFont systemFontOfSize:12
                                                                 weight:NSFontWeightSemibold]
                                        }];
}

static NSImage *MSSmallAppIcon(NSString *path) {
    NSImage *source = [[NSWorkspace sharedWorkspace] iconForFile:path];
    if (!source) {
        return nil;
    }
    NSImage *small = [[NSImage alloc] initWithSize:NSMakeSize(34, 34)];
    [small lockFocus];
    [source drawInRect:NSMakeRect(0, 0, 34, 34)
              fromRect:NSZeroRect
             operation:NSCompositingOperationCopy
              fraction:1.0
        respectFlipped:YES
                 hints:@{NSImageHintInterpolation : @(NSImageInterpolationHigh)}];
    [small unlockFocus];
    return small;
}

static int32_t MSRequestNormalQuit(NSString *groupID) {
    int32_t requested = 0;
    for (NSRunningApplication *application in NSWorkspace.sharedWorkspace.runningApplications) {
        NSString *bundlePath = application.bundleURL.path;
        BOOL isMainApplication = [bundlePath isEqualToString:groupID];
        BOOL isRegularProcessInsideBundle =
            application.activationPolicy == NSApplicationActivationPolicyRegular &&
            [application.executableURL.path
                hasPrefix:[groupID stringByAppendingString:@"/"]];
        if ((isMainApplication || isRegularProcessInsideBundle) && [application terminate]) {
            requested += 1;
        }
    }
    if (requested > 0) {
        return requested;
    }
    return ms_terminate_group(groupID.UTF8String, false);
}

typedef NS_ENUM(NSInteger, MSMonitorMode) {
    MSMonitorModeMemory = 0,
    MSMonitorModePorts = 1,
};

static BOOL MSRefreshResultIsCurrent(NSUInteger requestGeneration,
                                     NSUInteger currentGeneration,
                                     MSMonitorMode requestMode,
                                     MSMonitorMode currentMode) {
    return requestGeneration == currentGeneration && requestMode == currentMode;
}

static NSDictionary *MSItemForActionButton(NSArray<NSDictionary *> *items, NSButton *sender,
                                           NSString *keyField) {
    NSString *stableID = sender.identifier;
    if (stableID.length == 0) {
        return nil;
    }
    for (NSDictionary *item in items) {
        if ([item[keyField] isEqualToString:stableID]) {
            return item;
        }
    }
    return nil;
}

static BOOL MSAutomaticRefreshAllowed(BOOL windowVisible, BOOL windowMiniaturized,
                                      BOOL applicationHidden) {
    return windowVisible && !windowMiniaturized && !applicationHidden;
}

@interface MSMeterView : NSView
@property(nonatomic) double fraction;
@end

@implementation MSMeterView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        self.wantsLayer = YES;
        self.layer.cornerRadius = 3.0;
    }
    return self;
}

- (void)setFraction:(double)fraction {
    _fraction = MIN(1.0, MAX(0.0, fraction));
    [self setNeedsDisplay:YES];
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect bounds = self.bounds;
    [MSColor(0x263038) setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:3 yRadius:3] fill];
    if (_fraction > 0) {
        NSRect valueRect = bounds;
        valueRect.size.width = MAX(4.0, NSWidth(bounds) * _fraction);
        NSColor *fill = _fraction >= 0.72 ? MSColor(0xff9f43) : MSColor(0x42d6a4);
        [fill setFill];
        [[NSBezierPath bezierPathWithRoundedRect:valueRect xRadius:3 yRadius:3] fill];
    }
}

@end

@interface MSAppCellView : NSTableCellView
@property(nonatomic, strong) NSTextField *nameLabel;
@property(nonatomic, strong) NSTextField *pathLabel;
@end

@implementation MSAppCellView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        NSImageView *iconView = [[NSImageView alloc] initWithFrame:NSZeroRect];
        iconView.translatesAutoresizingMaskIntoConstraints = NO;
        iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
        [self addSubview:iconView];
        self.imageView = iconView;

        _nameLabel = MSLabel(@"", [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold],
                             MSColor(0xf4f7f6));
        _pathLabel = MSLabel(@"", [NSFont systemFontOfSize:10 weight:NSFontWeightRegular],
                             MSColor(0x77848c));
        [self addSubview:_nameLabel];
        [self addSubview:_pathLabel];

        [NSLayoutConstraint activateConstraints:@[
            [self.imageView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8],
            [self.imageView.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [self.imageView.widthAnchor constraintEqualToConstant:34],
            [self.imageView.heightAnchor constraintEqualToConstant:34],
            [_nameLabel.leadingAnchor constraintEqualToAnchor:self.imageView.trailingAnchor constant:12],
            [_nameLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [_nameLabel.bottomAnchor constraintEqualToAnchor:self.centerYAnchor constant:1],
            [_pathLabel.leadingAnchor constraintEqualToAnchor:_nameLabel.leadingAnchor],
            [_pathLabel.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-6],
            [_pathLabel.topAnchor constraintEqualToAnchor:self.centerYAnchor constant:3],
        ]];
    }
    return self;
}

@end

@interface MSActionCellView : NSTableCellView
@property(nonatomic, strong) NSButton *quitButton;
@property(nonatomic, strong) NSButton *forceButton;
@end

@implementation MSActionCellView
@end

@interface MSPortActionCellView : NSTableCellView
@property(nonatomic, strong) NSButton *diagnosticButton;
@property(nonatomic, strong) NSButton *terminateButton;
@property(nonatomic, strong) NSButton *forceButton;
@end

@implementation MSPortActionCellView
@end

@interface MSRowView : NSTableRowView
@end

@implementation MSRowView

- (void)drawBackgroundInRect:(NSRect)dirtyRect {
    [MSColor(0x12181d) setFill];
    NSRectFill(dirtyRect);
}

- (void)drawSelectionInRect:(NSRect)dirtyRect {
    [MSColor(0x1d3a34) setFill];
    NSRectFill(dirtyRect);
}

@end

@interface MSMemorySentryDelegate
    : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTableViewDataSource,
                NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTableView *tableView;
@property(nonatomic, strong) NSSearchField *searchField;
@property(nonatomic, strong) NSSegmentedControl *modeControl;
@property(nonatomic, strong) NSTextField *subtitleLabel;
@property(nonatomic, strong) NSTextField *totalTitleLabel;
@property(nonatomic, strong) NSTextField *countTitleLabel;
@property(nonatomic, strong) NSTextField *peakTitleLabel;
@property(nonatomic, strong) NSTextField *totalLabel;
@property(nonatomic, strong) NSTextField *countLabel;
@property(nonatomic, strong) NSTextField *peakLabel;
@property(nonatomic, strong) NSTextField *statusLabel;
@property(nonatomic, strong) NSButton *refreshButton;
@property(nonatomic, strong) NSArray<NSDictionary *> *items;
@property(nonatomic, strong) NSArray<NSDictionary *> *filteredItems;
@property(nonatomic, strong) NSArray<NSDictionary *> *memoryItemsCache;
@property(nonatomic, strong) NSArray<NSDictionary *> *portItemsCache;
@property(nonatomic, strong) NSCache<NSString *, NSImage *> *iconCache;
@property(nonatomic, strong) NSTimer *refreshTimer;
@property(nonatomic) MSMonitorMode mode;
@property(nonatomic) BOOL refreshing;
@property(nonatomic) BOOL refreshPending;
@property(nonatomic) NSUInteger refreshGeneration;
@property(nonatomic) BOOL scrollToTopAfterRefresh;
@property(nonatomic) NSTimeInterval lastMemoryReliefUptime;
- (void)configureTableForMode:(MSMonitorMode)mode;
- (void)startRefreshSupersedingCurrent:(BOOL)supersede;
- (NSView *)portTableView:(NSTableView *)tableView
       viewForTableColumn:(NSTableColumn *)tableColumn
                      row:(NSInteger)row;
- (BOOL)automaticRefreshAllowed;
- (void)startAutomaticRefreshTimer;
- (void)stopAutomaticRefreshTimer;
- (void)resumeAutomaticRefresh;
@end

@implementation MSMemorySentryDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    self.items = @[];
    self.filteredItems = @[];
    self.memoryItemsCache = @[];
    self.portItemsCache = @[];
    self.iconCache = [[NSCache alloc] init];
    self.iconCache.countLimit = 32;
    self.mode = MSMonitorModeMemory;
    [self buildMainMenu];
    [self buildWindow];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
    [self refresh:nil];
    [self startAutomaticRefreshTimer];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    (void)notification;
    [self stopAutomaticRefreshTimer];
}

- (void)applicationDidHide:(NSNotification *)notification {
    (void)notification;
    [self stopAutomaticRefreshTimer];
    [self.iconCache removeAllObjects];
    MSReleaseUnusedMemory();
}

- (void)applicationDidUnhide:(NSNotification *)notification {
    (void)notification;
    [self resumeAutomaticRefresh];
}

- (void)applicationDidBecomeActive:(NSNotification *)notification {
    (void)notification;
    [self resumeAutomaticRefresh];
}

- (void)windowDidMiniaturize:(NSNotification *)notification {
    (void)notification;
    [self stopAutomaticRefreshTimer];
    [self.iconCache removeAllObjects];
    MSReleaseUnusedMemory();
}

- (void)windowDidDeminiaturize:(NSNotification *)notification {
    (void)notification;
    [self resumeAutomaticRefresh];
}

- (BOOL)automaticRefreshAllowed {
    return self.window &&
           MSAutomaticRefreshAllowed(self.window.isVisible, self.window.isMiniaturized,
                                     NSApp.isHidden);
}

- (void)startAutomaticRefreshTimer {
    if (self.refreshTimer || ![self automaticRefreshAllowed]) {
        return;
    }
    self.refreshTimer = [NSTimer scheduledTimerWithTimeInterval:5.0
                                                         target:self
                                                       selector:@selector(automaticRefresh:)
                                                       userInfo:nil
                                                        repeats:YES];
}

- (void)stopAutomaticRefreshTimer {
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
}

- (void)resumeAutomaticRefresh {
    if (![self automaticRefreshAllowed]) {
        return;
    }
    [self startAutomaticRefreshTimer];
    [self refresh:nil];
}

- (void)automaticRefresh:(NSTimer *)timer {
    if (![self automaticRefreshAllowed]) {
        [self stopAutomaticRefreshTimer];
        return;
    }
    [self refresh:timer];
}

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@""];
    NSMenuItem *appMenuItem = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
    [mainMenu addItem:appMenuItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"资源哨兵"];
    [appMenu addItemWithTitle:@"关于资源哨兵"
                       action:@selector(orderFrontStandardAboutPanel:)
                keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"隐藏资源哨兵"
                       action:@selector(hide:)
                keyEquivalent:@"h"];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quitItem = [[NSMenuItem alloc] initWithTitle:@"退出资源哨兵"
                                                     action:@selector(terminate:)
                                              keyEquivalent:@"q"];
    [appMenu addItem:quitItem];
    appMenuItem.submenu = appMenu;
    NSApp.mainMenu = mainMenu;
}

- (NSView *)metricCardWithTitle:(NSString *)title {
    NSView *card = [[NSView alloc] initWithFrame:NSZeroRect];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.wantsLayer = YES;
    card.layer.backgroundColor = MSColor(0x151c21).CGColor;
    card.layer.cornerRadius = 12.0;
    card.layer.borderColor = MSColor(0x263038).CGColor;
    card.layer.borderWidth = 1.0;

    NSTextField *titleLabel =
        MSLabel(title, [NSFont systemFontOfSize:11 weight:NSFontWeightMedium], MSColor(0x8f9aa1));
    titleLabel.tag = 500;
    NSFont *numberFont = [NSFont fontWithName:@"DIN Alternate Bold" size:26]
                             ?: [NSFont monospacedDigitSystemFontOfSize:25 weight:NSFontWeightBold];
    NSTextField *numberLabel = MSLabel(@"—", numberFont, MSColor(0xf4f7f6));
    numberLabel.tag = 501;
    [card addSubview:titleLabel];
    [card addSubview:numberLabel];
    [NSLayoutConstraint activateConstraints:@[
        [card.heightAnchor constraintEqualToConstant:86],
        [titleLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [titleLabel.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [titleLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [numberLabel.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [numberLabel.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [numberLabel.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-13],
    ]];
    return card;
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 960, 680);
    NSWindowStyleMask style = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                              NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                             styleMask:style
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    self.window.title = @"资源哨兵";
    self.window.minSize = NSMakeSize(820, 580);
    self.window.delegate = self;
    self.window.titlebarAppearsTransparent = YES;
    self.window.titleVisibility = NSWindowTitleHidden;
    self.window.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    self.window.backgroundColor = MSColor(0x0d1115);
    [self.window center];

    NSView *root = self.window.contentView;
    root.wantsLayer = YES;
    root.layer.backgroundColor = MSColor(0x0d1115).CGColor;

    NSTextField *eyebrow =
        MSLabel(@"LOCAL RESOURCE MONITOR",
                [NSFont fontWithName:@"Avenir Next Demi Bold" size:10]
                    ?: [NSFont systemFontOfSize:10 weight:NSFontWeightSemibold],
                MSColor(0x42d6a4));
    NSTextField *title =
        MSLabel(@"资源哨兵",
                [NSFont fontWithName:@"Avenir Next Demi Bold" size:30]
                    ?: [NSFont systemFontOfSize:30 weight:NSFontWeightBold],
                MSColor(0xf4f7f6));
    self.subtitleLabel =
        MSLabel(@"找出真正吃内存的软件，确认后再退出。所有数据只在本机处理。",
                [NSFont systemFontOfSize:12 weight:NSFontWeightRegular], MSColor(0x8f9aa1));
    [root addSubview:eyebrow];
    [root addSubview:title];
    [root addSubview:self.subtitleLabel];

    self.modeControl = [[NSSegmentedControl alloc] initWithFrame:NSZeroRect];
    self.modeControl.translatesAutoresizingMaskIntoConstraints = NO;
    self.modeControl.segmentCount = 2;
    [self.modeControl setLabel:@"内存" forSegment:0];
    [self.modeControl setLabel:@"端口" forSegment:1];
    self.modeControl.selectedSegment = MSMonitorModeMemory;
    self.modeControl.segmentStyle = NSSegmentStyleRounded;
    self.modeControl.target = self;
    self.modeControl.action = @selector(modeChanged:);
    [root addSubview:self.modeControl];

    NSView *totalCard = [self metricCardWithTitle:@"软件驻留内存合计"];
    NSView *countCard = [self metricCardWithTitle:@"正在运行的软件"];
    NSView *peakCard = [self metricCardWithTitle:@"当前最大驻留内存"];
    self.totalTitleLabel = (NSTextField *)[totalCard viewWithTag:500];
    self.countTitleLabel = (NSTextField *)[countCard viewWithTag:500];
    self.peakTitleLabel = (NSTextField *)[peakCard viewWithTag:500];
    self.totalLabel = (NSTextField *)[totalCard viewWithTag:501];
    self.countLabel = (NSTextField *)[countCard viewWithTag:501];
    self.peakLabel = (NSTextField *)[peakCard viewWithTag:501];
    NSStackView *metrics = [NSStackView stackViewWithViews:@[ totalCard, countCard, peakCard ]];
    metrics.translatesAutoresizingMaskIntoConstraints = NO;
    metrics.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    metrics.spacing = 12;
    metrics.distribution = NSStackViewDistributionFillEqually;
    [root addSubview:metrics];

    self.searchField = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.searchField.translatesAutoresizingMaskIntoConstraints = NO;
    self.searchField.placeholderString = @"搜索软件";
    self.searchField.delegate = self;
    self.searchField.font = [NSFont systemFontOfSize:13];
    self.searchField.drawsBackground = YES;
    self.searchField.backgroundColor = MSColor(0x151c21);
    self.searchField.textColor = MSColor(0xf4f7f6);
    ((NSSearchFieldCell *)self.searchField.cell).placeholderAttributedString =
        [[NSAttributedString alloc] initWithString:@"搜索软件"
                                        attributes:@{
                                            NSForegroundColorAttributeName : MSColor(0x66737b),
                                            NSFontAttributeName : [NSFont systemFontOfSize:13]
                                        }];
    [root addSubview:self.searchField];

    self.refreshButton = [NSButton buttonWithTitle:@"刷新"
                                            target:self
                                            action:@selector(refresh:)];
    self.refreshButton.translatesAutoresizingMaskIntoConstraints = NO;
    MSStyleButton(self.refreshButton, MSColor(0x42d6a4));
    [root addSubview:self.refreshButton];

    self.statusLabel =
        MSLabel(@"正在读取本机内存…", [NSFont systemFontOfSize:11], MSColor(0x77848c));
    self.statusLabel.alignment = NSTextAlignmentRight;
    [root addSubview:self.statusLabel];

    self.tableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.tableView.delegate = self;
    self.tableView.dataSource = self;
    self.tableView.rowHeight = 58;
    self.tableView.headerView =
        [[NSTableHeaderView alloc] initWithFrame:NSMakeRect(0, 0, 0, 26)];
    self.tableView.backgroundColor = MSColor(0x12181d);
    self.tableView.gridStyleMask = NSTableViewSolidHorizontalGridLineMask;
    self.tableView.gridColor = MSColor(0x20292f);
    self.tableView.selectionHighlightStyle = NSTableViewSelectionHighlightStyleRegular;
    self.tableView.intercellSpacing = NSMakeSize(0, 0);
    self.tableView.style = NSTableViewStyleFullWidth;

    [self configureTableForMode:MSMonitorModeMemory];

    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    scrollView.documentView = self.tableView;
    scrollView.hasVerticalScroller = YES;
    scrollView.autohidesScrollers = YES;
    scrollView.drawsBackground = YES;
    scrollView.backgroundColor = MSColor(0x12181d);
    scrollView.wantsLayer = YES;
    scrollView.layer.cornerRadius = 12.0;
    scrollView.layer.borderColor = MSColor(0x263038).CGColor;
    scrollView.layer.borderWidth = 1.0;
    [root addSubview:scrollView];

    [NSLayoutConstraint activateConstraints:@[
        [eyebrow.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:32],
        [eyebrow.topAnchor constraintEqualToAnchor:root.topAnchor constant:28],
        [title.leadingAnchor constraintEqualToAnchor:eyebrow.leadingAnchor],
        [title.topAnchor constraintEqualToAnchor:eyebrow.bottomAnchor constant:1],
        [self.subtitleLabel.leadingAnchor constraintEqualToAnchor:eyebrow.leadingAnchor],
        [self.subtitleLabel.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:2],
        [self.subtitleLabel.trailingAnchor
            constraintLessThanOrEqualToAnchor:self.modeControl.leadingAnchor
                                     constant:-20],
        [self.modeControl.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-32],
        [self.modeControl.topAnchor constraintEqualToAnchor:root.topAnchor constant:34],
        [self.modeControl.widthAnchor constraintEqualToConstant:176],
        [self.modeControl.heightAnchor constraintEqualToConstant:28],

        [metrics.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:32],
        [metrics.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-32],
        [metrics.topAnchor constraintEqualToAnchor:self.subtitleLabel.bottomAnchor constant:18],

        [self.searchField.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:32],
        [self.searchField.topAnchor constraintEqualToAnchor:metrics.bottomAnchor constant:16],
        [self.searchField.widthAnchor constraintEqualToConstant:270],
        [self.searchField.heightAnchor constraintEqualToConstant:28],
        [self.refreshButton.leadingAnchor constraintEqualToAnchor:self.searchField.trailingAnchor
                                                         constant:10],
        [self.refreshButton.centerYAnchor constraintEqualToAnchor:self.searchField.centerYAnchor],
        [self.refreshButton.widthAnchor constraintEqualToConstant:72],
        [self.refreshButton.heightAnchor constraintEqualToConstant:28],
        [self.statusLabel.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-34],
        [self.statusLabel.centerYAnchor constraintEqualToAnchor:self.searchField.centerYAnchor],
        [self.statusLabel.leadingAnchor
            constraintGreaterThanOrEqualToAnchor:self.refreshButton.trailingAnchor
                                         constant:12],

        [scrollView.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:32],
        [scrollView.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-32],
        [scrollView.topAnchor constraintEqualToAnchor:self.searchField.bottomAnchor constant:13],
        [scrollView.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-26],
    ]];
}

- (void)configureTableForMode:(MSMonitorMode)mode {
    if (self.tableView.tableColumns.count == 0) {
        for (NSInteger index = 0; index < 7; index += 1) {
            NSTableColumn *column =
                [[NSTableColumn alloc] initWithIdentifier:
                                             [NSString stringWithFormat:@"column%ld", index]];
            column.resizingMask = NSTableColumnUserResizingMask;
            [self.tableView addTableColumn:column];
        }
    }
    NSArray<NSArray *> *columnSpecs =
        mode == MSMonitorModeMemory
            ? @[
                  @[ @"rank", @44, @"排名" ],
                  @[ @"app", @270, @"软件" ],
                  @[ @"memory", @108, @"驻留内存" ],
                  @[ @"footprint", @108, @"系统内存" ],
                  @[ @"processes", @64, @"进程" ],
                  @[ @"share", @130, @"相对占用" ],
                  @[ @"actions", @142, @"操作" ],
              ]
            : @[
                  @[ @"port", @96, @"端口" ],
                  @[ @"portProcess", @292, @"进程" ],
                  @[ @"pid", @76, @"PID" ],
                  @[ @"address", @160, @"监听地址" ],
                  @[ @"portActions", @230, @"操作" ],
                  @[ @"portSpacer1", @1, @"" ],
                  @[ @"portSpacer2", @1, @"" ],
              ];
    self.tableView.columnAutoresizingStyle = NSTableViewNoColumnAutoresizing;
    for (NSInteger index = 0; index < (NSInteger)columnSpecs.count; index += 1) {
        NSArray *spec = columnSpecs[index];
        NSTableColumn *column = self.tableView.tableColumns[index];
        column.hidden = NO;
        column.identifier = spec[0];
        column.minWidth = 0;
        column.width = [spec[1] doubleValue];
        column.minWidth = column.width;
        column.headerCell.stringValue = spec[2];
        column.headerCell.alignment =
            [spec[0] isEqualToString:@"app"] || [spec[0] isEqualToString:@"portProcess"] ||
                    [spec[0] isEqualToString:@"address"]
                ? NSTextAlignmentLeft
                : NSTextAlignmentCenter;
    }
    [self.tableView reloadData];
    NSScrollView *scrollView = self.tableView.enclosingScrollView;
    if (scrollView) {
        [scrollView.contentView scrollToPoint:NSZeroPoint];
        [scrollView reflectScrolledClipView:scrollView.contentView];
    }
}

- (void)modeChanged:(NSSegmentedControl *)sender {
    MSMonitorMode selectedMode = (MSMonitorMode)sender.selectedSegment;
    if (selectedMode == self.mode) {
        return;
    }
    self.mode = selectedMode;
    self.scrollToTopAfterRefresh = YES;
    self.items = selectedMode == MSMonitorModePorts ? self.portItemsCache : self.memoryItemsCache;
    self.filteredItems = self.items;
    self.searchField.stringValue = @"";
    self.totalLabel.stringValue = @"—";
    self.countLabel.stringValue = @"—";
    self.peakLabel.stringValue = @"—";
    if (selectedMode == MSMonitorModePorts) {
        self.subtitleLabel.stringValue = @"查找正在监听的 TCP 端口，确认后结束占用进程。";
        self.totalTitleLabel.stringValue = @"监听中的端口";
        self.countTitleLabel.stringValue = @"占用端口的进程";
        self.peakTitleLabel.stringValue = @"当前最小端口";
        self.searchField.placeholderString = @"搜索端口、进程或 PID";
        self.statusLabel.stringValue = @"正在读取监听端口…";
    } else {
        self.subtitleLabel.stringValue =
            @"找出真正吃内存的软件，确认后再退出。所有数据只在本机处理。";
        self.totalTitleLabel.stringValue = @"软件驻留内存合计";
        self.countTitleLabel.stringValue = @"正在运行的软件";
        self.peakTitleLabel.stringValue = @"当前最大驻留内存";
        self.searchField.placeholderString = @"搜索软件";
        self.statusLabel.stringValue = @"正在读取本机内存…";
    }
    ((NSSearchFieldCell *)self.searchField.cell).placeholderAttributedString =
        [[NSAttributedString alloc] initWithString:self.searchField.placeholderString
                                        attributes:@{
                                            NSForegroundColorAttributeName : MSColor(0x66737b),
                                            NSFontAttributeName : [NSFont systemFontOfSize:13]
                                        }];
    [self configureTableForMode:selectedMode];
    [self applyFilter];
    [self startRefreshSupersedingCurrent:YES];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return self.filteredItems.count;
}

- (NSTableRowView *)tableView:(NSTableView *)tableView rowViewForRow:(NSInteger)row {
    (void)row;
    static NSUserInterfaceItemIdentifier const identifier = @"MSRowView";
    MSRowView *rowView = [tableView makeViewWithIdentifier:identifier owner:self];
    if (!rowView) {
        rowView = [[MSRowView alloc] initWithFrame:NSZeroRect];
        rowView.identifier = identifier;
    }
    return rowView;
}

- (NSView *)plainCellWithIdentifier:(NSString *)identifier alignment:(NSTextAlignment)alignment {
    NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
    cell.identifier = identifier;
    NSTextField *label =
        MSLabel(@"", [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium],
                MSColor(0xcbd2d1));
    label.alignment = alignment;
    label.tag = 100;
    [cell addSubview:label];
    [NSLayoutConstraint activateConstraints:@[
        [label.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:6],
        [label.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-6],
        [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

- (NSView *)tableView:(NSTableView *)tableView
    viewForTableColumn:(NSTableColumn *)tableColumn
                   row:(NSInteger)row {
    if (self.mode == MSMonitorModePorts) {
        return [self portTableView:tableView viewForTableColumn:tableColumn row:row];
    }
    NSDictionary *item = self.filteredItems[row];
    NSString *column = tableColumn.identifier;
    NSView *cell = [tableView makeViewWithIdentifier:tableColumn.identifier owner:self];

    if ([column isEqualToString:@"app"]) {
        MSAppCellView *appCell = (MSAppCellView *)cell;
        if (!appCell) {
            appCell = [[MSAppCellView alloc] initWithFrame:NSZeroRect];
            appCell.identifier = tableColumn.identifier;
        }
        NSString *path = item[@"bundlePath"];
        NSImage *icon = [self.iconCache objectForKey:path];
        if (!icon) {
            icon = MSSmallAppIcon(path);
            if (icon) {
                [self.iconCache setObject:icon forKey:path];
            }
        }
        appCell.imageView.image = icon;
        appCell.nameLabel.stringValue = item[@"name"] ?: @"未知软件";
        appCell.nameLabel.textColor = MSColor(0xf4f7f6);
        appCell.pathLabel.stringValue = path ?: @"";
        return appCell;
    }

    if ([column isEqualToString:@"share"]) {
        NSTableCellView *meterCell = (NSTableCellView *)cell;
        if (!meterCell) {
            meterCell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
            meterCell.identifier = tableColumn.identifier;
            MSMeterView *meter = [[MSMeterView alloc] initWithFrame:NSZeroRect];
            meter.translatesAutoresizingMaskIntoConstraints = NO;
            [meterCell addSubview:meter];
            [NSLayoutConstraint activateConstraints:@[
                [meter.leadingAnchor constraintEqualToAnchor:meterCell.leadingAnchor constant:12],
                [meter.trailingAnchor constraintEqualToAnchor:meterCell.trailingAnchor constant:-12],
                [meter.centerYAnchor constraintEqualToAnchor:meterCell.centerYAnchor],
                [meter.heightAnchor constraintEqualToConstant:6],
            ]];
        }
        unsigned long long peak =
            [self.filteredItems.firstObject[@"memoryBytes"] unsignedLongLongValue];
        unsigned long long value = [item[@"memoryBytes"] unsignedLongLongValue];
        MSMeterView *meter = (MSMeterView *)meterCell.subviews.firstObject;
        meter.fraction = peak == 0 ? 0 : (double)value / (double)peak;
        return meterCell;
    }

    if ([column isEqualToString:@"actions"]) {
        MSActionCellView *actionCell = (MSActionCellView *)cell;
        if (!actionCell) {
            actionCell = [[MSActionCellView alloc] initWithFrame:NSZeroRect];
            actionCell.identifier = tableColumn.identifier;
            NSButton *quitButton = [NSButton buttonWithTitle:@"退出"
                                                      target:self
                                                      action:@selector(quitSelected:)];
            quitButton.translatesAutoresizingMaskIntoConstraints = NO;
            MSStyleButton(quitButton, MSColor(0x42d6a4));
            NSButton *forceButton = [NSButton buttonWithTitle:@"强制"
                                                       target:self
                                                       action:@selector(forceQuitSelected:)];
            forceButton.translatesAutoresizingMaskIntoConstraints = NO;
            MSStyleButton(forceButton, MSColor(0xff9f43));
            actionCell.quitButton = quitButton;
            actionCell.forceButton = forceButton;
            [actionCell addSubview:quitButton];
            [actionCell addSubview:forceButton];
            [NSLayoutConstraint activateConstraints:@[
                [quitButton.leadingAnchor constraintEqualToAnchor:actionCell.leadingAnchor constant:4],
                [quitButton.centerYAnchor constraintEqualToAnchor:actionCell.centerYAnchor],
                [quitButton.widthAnchor constraintEqualToConstant:60],
                [quitButton.heightAnchor constraintEqualToConstant:26],
                [forceButton.leadingAnchor constraintEqualToAnchor:quitButton.trailingAnchor constant:5],
                [forceButton.centerYAnchor constraintEqualToAnchor:actionCell.centerYAnchor],
                [forceButton.widthAnchor constraintEqualToConstant:60],
                [forceButton.heightAnchor constraintEqualToConstant:26],
            ]];
        }
        NSButton *quitButton = actionCell.quitButton;
        NSButton *forceButton = actionCell.forceButton;
        quitButton.identifier = item[@"groupId"];
        forceButton.identifier = item[@"groupId"];
        BOOL isProtected = [item[@"protected"] boolValue];
        BOOL isCurrentApplication = [item[@"currentApplication"] boolValue];
        BOOL isBlocked = isProtected || isCurrentApplication;
        NSString *blockedToolTip =
            isCurrentApplication ? @"当前应用不能在这里退出" : @"系统核心进程不可在此退出";
        quitButton.enabled = !isBlocked;
        forceButton.enabled = !isBlocked;
        quitButton.toolTip = isBlocked ? blockedToolTip : @"正常退出";
        forceButton.toolTip = isBlocked ? blockedToolTip : @"立即强制退出";
        return actionCell;
    }

    NSTextAlignment alignment =
        [column isEqualToString:@"rank"] ? NSTextAlignmentCenter : NSTextAlignmentRight;
    NSTableCellView *plainCell = (NSTableCellView *)cell;
    if (!plainCell) {
        plainCell = (NSTableCellView *)[self plainCellWithIdentifier:column alignment:alignment];
    }
    NSTextField *label = (NSTextField *)[plainCell viewWithTag:100];
    if ([column isEqualToString:@"rank"]) {
        label.stringValue = [NSString stringWithFormat:@"%ld", row + 1];
        label.textColor = row < 3 ? MSColor(0xff9f43) : MSColor(0x66737b);
    } else if ([column isEqualToString:@"memory"]) {
        label.stringValue = MSFormatBytes([item[@"memoryBytes"] unsignedLongLongValue]);
        label.textColor = MSColor(0xf4f7f6);
        plainCell.toolTip = @"当前实际驻留在物理内存中的进程页面（RSS）";
    } else if ([column isEqualToString:@"footprint"]) {
        label.stringValue = MSFormatBytes([item[@"footprintBytes"] unsignedLongLongValue]);
        label.textColor = MSColor(0x8f9aa1);
        plainCell.toolTip = @"macOS 活动监视器口径，包含压缩内存等仍归属于进程的内存";
    } else if ([column isEqualToString:@"processes"]) {
        label.stringValue = [NSString stringWithFormat:@"%@ 个", item[@"processCount"]];
        label.textColor = MSColor(0x8f9aa1);
    }
    return plainCell;
}

- (NSView *)portTableView:(NSTableView *)tableView
       viewForTableColumn:(NSTableColumn *)tableColumn
                      row:(NSInteger)row {
    NSDictionary *item = self.filteredItems[row];
    NSString *column = tableColumn.identifier;
    NSView *cell = [tableView makeViewWithIdentifier:column owner:self];

    if ([column isEqualToString:@"portProcess"]) {
        MSAppCellView *processCell = (MSAppCellView *)cell;
        if (!processCell) {
            processCell = [[MSAppCellView alloc] initWithFrame:NSZeroRect];
            processCell.identifier = column;
        }
        NSString *bundlePath = item[@"bundlePath"] ?: @"";
        NSString *executablePath = item[@"executablePath"] ?: @"";
        NSString *iconPath = bundlePath.length > 0 ? bundlePath : executablePath;
        NSImage *icon = iconPath.length > 0 ? [self.iconCache objectForKey:iconPath] : nil;
        if (!icon && iconPath.length > 0) {
            icon = MSSmallAppIcon(iconPath);
            if (icon) {
                [self.iconCache setObject:icon forKey:iconPath];
            }
        }
        processCell.imageView.image = icon;
        processCell.nameLabel.stringValue = item[@"processName"] ?: @"未知进程";
        processCell.pathLabel.stringValue =
            executablePath.length > 0 ? executablePath : @"系统未提供可执行路径";
        return processCell;
    }

    if ([column isEqualToString:@"portActions"]) {
        MSPortActionCellView *actionCell = (MSPortActionCellView *)cell;
        if (!actionCell) {
            actionCell = [[MSPortActionCellView alloc] initWithFrame:NSZeroRect];
            actionCell.identifier = column;
            NSButton *diagnosticButton = [NSButton buttonWithTitle:@"复制"
                                                           target:self
                                                           action:@selector(copyPortCommand:)];
            diagnosticButton.translatesAutoresizingMaskIntoConstraints = NO;
            NSColor *copyAccent = MSColor(0x4aa8ff);
            MSStyleButton(diagnosticButton, copyAccent);
            diagnosticButton.layer.backgroundColor =
                [copyAccent colorWithAlphaComponent:0.24].CGColor;
            diagnosticButton.layer.borderColor =
                [copyAccent colorWithAlphaComponent:0.85].CGColor;
            NSButton *terminateButton = [NSButton buttonWithTitle:@"结束"
                                                          target:self
                                                          action:@selector(terminatePortSelected:)];
            terminateButton.translatesAutoresizingMaskIntoConstraints = NO;
            MSStyleButton(terminateButton, MSColor(0x42d6a4));
            NSButton *forceButton = [NSButton buttonWithTitle:@"强制"
                                                       target:self
                                                       action:@selector(forceTerminatePortSelected:)];
            forceButton.translatesAutoresizingMaskIntoConstraints = NO;
            MSStyleButton(forceButton, MSColor(0xff9f43));
            actionCell.diagnosticButton = diagnosticButton;
            actionCell.terminateButton = terminateButton;
            actionCell.forceButton = forceButton;
            [actionCell addSubview:diagnosticButton];
            [actionCell addSubview:terminateButton];
            [actionCell addSubview:forceButton];
            [NSLayoutConstraint activateConstraints:@[
                [diagnosticButton.leadingAnchor
                    constraintEqualToAnchor:actionCell.leadingAnchor
                                     constant:5],
                [diagnosticButton.centerYAnchor constraintEqualToAnchor:actionCell.centerYAnchor],
                [diagnosticButton.widthAnchor constraintEqualToConstant:54],
                [diagnosticButton.heightAnchor constraintEqualToConstant:26],
                [terminateButton.leadingAnchor
                    constraintEqualToAnchor:diagnosticButton.trailingAnchor
                                                               constant:5],
                [terminateButton.centerYAnchor constraintEqualToAnchor:actionCell.centerYAnchor],
                [terminateButton.widthAnchor constraintEqualToConstant:60],
                [terminateButton.heightAnchor constraintEqualToConstant:26],
                [forceButton.leadingAnchor constraintEqualToAnchor:terminateButton.trailingAnchor
                                                           constant:5],
                [forceButton.centerYAnchor constraintEqualToAnchor:actionCell.centerYAnchor],
                [forceButton.widthAnchor constraintEqualToConstant:60],
                [forceButton.heightAnchor constraintEqualToConstant:26],
            ]];
        }
        NSString *stableID = item[@"id"];
        actionCell.diagnosticButton.identifier = stableID;
        actionCell.terminateButton.identifier = stableID;
        actionCell.forceButton.identifier = stableID;
        BOOL isProtected = [item[@"protected"] boolValue];
        actionCell.terminateButton.enabled = !isProtected;
        actionCell.forceButton.enabled = !isProtected;
        actionCell.diagnosticButton.toolTip = @"复制 lsof 诊断命令";
        actionCell.terminateButton.toolTip =
            isProtected ? @"系统进程不可在此结束" : @"发送正常结束信号";
        actionCell.forceButton.toolTip =
            isProtected ? @"系统进程不可在此结束" : @"立即强制结束进程";
        return actionCell;
    }

    NSTextAlignment alignment =
        [column isEqualToString:@"address"] ? NSTextAlignmentLeft : NSTextAlignmentRight;
    NSTableCellView *plainCell = (NSTableCellView *)cell;
    if (!plainCell) {
        plainCell = (NSTableCellView *)[self plainCellWithIdentifier:column alignment:alignment];
    }
    NSTextField *label = (NSTextField *)[plainCell viewWithTag:100];
    if ([column isEqualToString:@"port"]) {
        label.stringValue = [NSString stringWithFormat:@"%@", item[@"port"]];
        label.textColor = MSColor(0xf4f7f6);
        label.font = [NSFont monospacedDigitSystemFontOfSize:12
                                                    weight:NSFontWeightSemibold];
    } else if ([column isEqualToString:@"pid"]) {
        label.stringValue = [NSString stringWithFormat:@"%@", item[@"pid"]];
        label.textColor = MSColor(0x8f9aa1);
    } else if ([column isEqualToString:@"address"]) {
        label.stringValue = item[@"address"] ?: @"";
        label.textColor = MSColor(0x8f9aa1);
        label.toolTip = label.stringValue;
    }
    return plainCell;
}

- (void)controlTextDidChange:(NSNotification *)notification {
    (void)notification;
    [self applyFilter];
}

- (void)applyFilter {
    NSString *query =
        [self.searchField.stringValue stringByTrimmingCharactersInSet:
                                          [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (query.length == 0) {
        self.filteredItems = self.items;
    } else {
        BOOL portsMode = self.mode == MSMonitorModePorts;
        NSPredicate *predicate =
            [NSPredicate predicateWithBlock:^BOOL(NSDictionary *item, NSDictionary *bindings) {
                (void)bindings;
                if (!portsMode) {
                    return [item[@"name"] localizedCaseInsensitiveContainsString:query];
                }
                NSArray<NSString *> *values = @[
                    [NSString stringWithFormat:@"%@", item[@"port"] ?: @""],
                    [NSString stringWithFormat:@"%@", item[@"pid"] ?: @""],
                    item[@"processName"] ?: @"",
                    item[@"executablePath"] ?: @"",
                    item[@"address"] ?: @"",
                ];
                for (NSString *value in values) {
                    if ([value localizedCaseInsensitiveContainsString:query]) {
                        return YES;
                    }
                }
                return NO;
            }];
        self.filteredItems = [self.items filteredArrayUsingPredicate:predicate];
    }
    [self.tableView reloadData];
}

- (void)refresh:(id)sender {
    (void)sender;
    [self startRefreshSupersedingCurrent:NO];
}

- (void)startRefreshSupersedingCurrent:(BOOL)supersede {
    if (self.refreshing) {
        if (supersede) {
            self.refreshGeneration += 1;
            self.refreshPending = YES;
        }
        return;
    }
    self.refreshPending = NO;
    self.refreshGeneration += 1;
    NSUInteger requestGeneration = self.refreshGeneration;
    self.refreshing = YES;
    self.refreshButton.enabled = NO;
    self.statusLabel.stringValue = @"正在扫描…";
    MSMonitorMode requestedMode = self.mode;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            char *rawJSON =
                requestedMode == MSMonitorModePorts ? ms_ports_snapshot_json() : ms_snapshot_json();
            NSData *data = rawJSON ? [NSData dataWithBytes:rawJSON length:strlen(rawJSON)] : nil;
            ms_free_string(rawJSON);
            NSError *error = nil;
            NSDictionary *snapshot =
                data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
            dispatch_async(dispatch_get_main_queue(), ^{
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf) {
                    return;
                }
                BOOL resultIsCurrent =
                    MSRefreshResultIsCurrent(requestGeneration, strongSelf.refreshGeneration,
                                             requestedMode, strongSelf.mode);
                NSArray *items =
                    [snapshot isKindOfClass:[NSDictionary class]] ? snapshot[@"items"] : nil;
                NSArray<NSDictionary *> *snapshotItems =
                    [items isKindOfClass:[NSArray class]] ? items : @[];
                if (!error && [snapshot isKindOfClass:[NSDictionary class]]) {
                    if (requestedMode == MSMonitorModePorts) {
                        strongSelf.portItemsCache = snapshotItems;
                    } else {
                        strongSelf.memoryItemsCache = snapshotItems;
                    }
                }
                if (!resultIsCurrent) {
                    strongSelf.refreshing = NO;
                    if (strongSelf.refreshPending) {
                        strongSelf.refreshPending = NO;
                        [strongSelf startRefreshSupersedingCurrent:NO];
                    }
                    return;
                }
                strongSelf.refreshing = NO;
                strongSelf.refreshButton.enabled = YES;
                if (error || ![snapshot isKindOfClass:[NSDictionary class]]) {
                    strongSelf.statusLabel.stringValue = @"读取失败，请重试";
                    strongSelf.statusLabel.textColor = MSColor(0xff9f43);
                    return;
                }
                NSString *snapshotError = snapshot[@"error"];
                if ([snapshotError isKindOfClass:[NSString class]] && snapshotError.length > 0) {
                    strongSelf.statusLabel.stringValue = snapshotError;
                    strongSelf.statusLabel.textColor = MSColor(0xff9f43);
                    return;
                }

                strongSelf.items = snapshotItems;
                [strongSelf applyFilter];
                if (strongSelf.scrollToTopAfterRefresh && strongSelf.filteredItems.count > 0) {
                    [strongSelf.tableView scrollRowToVisible:0];
                    strongSelf.scrollToTopAfterRefresh = NO;
                }
                if (requestedMode == MSMonitorModePorts) {
                    strongSelf.totalLabel.stringValue =
                        [NSString stringWithFormat:@"%@", snapshot[@"listenerCount"] ?: @0];
                    strongSelf.countLabel.stringValue =
                        [NSString stringWithFormat:@"%@", snapshot[@"processCount"] ?: @0];
                    strongSelf.peakLabel.stringValue =
                        [NSString stringWithFormat:@"%@", snapshot[@"lowestPort"] ?: @0];
                } else {
                    unsigned long long total = [snapshot[@"totalBytes"] unsignedLongLongValue];
                    unsigned long long peak =
                        [strongSelf.items.firstObject[@"memoryBytes"] unsignedLongLongValue];
                    strongSelf.totalLabel.stringValue = MSFormatBytes(total);
                    strongSelf.countLabel.stringValue =
                        [NSString stringWithFormat:@"%lu", (unsigned long)strongSelf.items.count];
                    strongSelf.peakLabel.stringValue = MSFormatBytes(peak);
                }
                strongSelf.statusLabel.stringValue =
                    [NSString stringWithFormat:@"%@ · 自动刷新",
                                               [NSDateFormatter
                                                   localizedStringFromDate:[NSDate date]
                                                                dateStyle:NSDateFormatterNoStyle
                                                                timeStyle:NSDateFormatterMediumStyle]];
                strongSelf.statusLabel.textColor = MSColor(0x77848c);
                NSTimeInterval uptime = NSProcessInfo.processInfo.systemUptime;
                if (uptime - strongSelf.lastMemoryReliefUptime >= 60.0) {
                    strongSelf.lastMemoryReliefUptime = uptime;
                    MSReleaseUnusedMemory();
                }
            });
        }
    });
}

- (NSDictionary *)itemForActionButton:(NSButton *)sender {
    return MSItemForActionButton(self.items, sender, @"groupId");
}

- (NSDictionary *)portItemForActionButton:(NSButton *)sender {
    return MSItemForActionButton(self.items, sender, @"id");
}

- (void)quitSelected:(NSButton *)sender {
    NSDictionary *item = [self itemForActionButton:sender];
    if (!item) {
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"退出“%@”？", item[@"name"]];
    alert.informativeText =
        @"将向该软件及其辅助进程发送正常退出请求。未保存的内容可能会提示你先保存。";
    [alert addButtonWithTitle:@"退出"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self terminateItem:item force:NO];
    }
}

- (void)forceQuitSelected:(NSButton *)sender {
    NSDictionary *item = [self itemForActionButton:sender];
    if (!item) {
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText = [NSString stringWithFormat:@"强制退出“%@”？", item[@"name"]];
    alert.informativeText = @"软件会立即停止，尚未保存的内容将丢失。请只在普通退出无效时使用。";
    [alert addButtonWithTitle:@"强制退出"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self terminateItem:item force:YES];
    }
}

- (void)copyPortCommand:(NSButton *)sender {
    NSDictionary *item = [self portItemForActionButton:sender];
    if (!item) {
        return;
    }
    NSString *command =
        [NSString stringWithFormat:@"lsof -nP -iTCP:%@ -sTCP:LISTEN", item[@"port"]];
    NSPasteboard *pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:command forType:NSPasteboardTypeString];
    self.statusLabel.stringValue =
        [NSString stringWithFormat:@"已复制端口 %@ 的诊断命令", item[@"port"]];
    self.statusLabel.textColor = MSColor(0x42d6a4);
}

- (void)terminatePortSelected:(NSButton *)sender {
    NSDictionary *item = [self portItemForActionButton:sender];
    if (!item) {
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText =
        [NSString stringWithFormat:@"结束“%@”？", item[@"processName"]];
    alert.informativeText =
        [NSString stringWithFormat:@"将向 PID %@ 发送正常结束信号，释放 TCP 端口 %@。进程有机会清理资源。",
                                   item[@"pid"], item[@"port"]];
    [alert addButtonWithTitle:@"结束进程"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self terminatePortItem:item force:NO];
    }
}

- (void)forceTerminatePortSelected:(NSButton *)sender {
    NSDictionary *item = [self portItemForActionButton:sender];
    if (!item) {
        return;
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleCritical;
    alert.messageText =
        [NSString stringWithFormat:@"强制结束“%@”？", item[@"processName"]];
    alert.informativeText =
        [NSString stringWithFormat:@"PID %@ 会立即停止并释放 TCP 端口 %@，尚未保存的数据可能丢失。",
                                   item[@"pid"], item[@"port"]];
    [alert addButtonWithTitle:@"强制结束"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        [self terminatePortItem:item force:YES];
    }
}

- (void)terminatePortItem:(NSDictionary *)item force:(BOOL)force {
    int32_t pid = [item[@"pid"] intValue];
    uint16_t port = [item[@"port"] unsignedShortValue];
    NSString *name = [item[@"processName"] copy];
    self.statusLabel.stringValue =
        [NSString stringWithFormat:@"%@“%@”以释放端口 %u…",
                                   force ? @"正在强制结束" : @"正在结束", name, port];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int32_t result = ms_terminate_port_process(pid, port, force);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            if (result >= 0) {
                strongSelf.statusLabel.stringValue =
                    [NSString stringWithFormat:@"已向“%@”发送%@信号",
                                               name, force ? @"强制结束" : @"正常结束"];
                strongSelf.statusLabel.textColor = MSColor(0x42d6a4);
            } else if (result == -1) {
                strongSelf.statusLabel.stringValue = @"该进程已不再占用这个端口";
                strongSelf.statusLabel.textColor = MSColor(0x8f9aa1);
            } else {
                strongSelf.statusLabel.stringValue = @"无法结束该进程，可能需要更高权限";
                strongSelf.statusLabel.textColor = MSColor(0xff9f43);
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), ^{
                               [weakSelf refresh:nil];
                           });
        });
    });
}

- (void)terminateItem:(NSDictionary *)item force:(BOOL)force {
    NSString *groupID = [item[@"groupId"] copy];
    NSString *name = [item[@"name"] copy];
    self.statusLabel.stringValue =
        [NSString stringWithFormat:@"%@“%@”…", force ? @"正在强制退出" : @"正在退出", name];
    if (!force) {
        int32_t result = MSRequestNormalQuit(groupID);
        [self finishTerminationWithResult:result name:name force:NO];
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        int32_t result = ms_terminate_group(groupID.UTF8String, true);
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) {
                return;
            }
            [strongSelf finishTerminationWithResult:result name:name force:YES];
        });
    });
}

- (void)finishTerminationWithResult:(int32_t)result name:(NSString *)name force:(BOOL)force {
    if (result >= 0) {
        self.statusLabel.stringValue =
            [NSString stringWithFormat:@"已向“%@”发送%@请求",
                                       name, force ? @"强制退出" : @"正常退出"];
        self.statusLabel.textColor = MSColor(0x42d6a4);
    } else if (result == -1) {
        self.statusLabel.stringValue = @"软件已经退出或未找到";
        self.statusLabel.textColor = MSColor(0x8f9aa1);
    } else {
        self.statusLabel.stringValue = @"部分进程无法退出，可能需要更高权限";
        self.statusLabel.textColor = MSColor(0xff9f43);
    }
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
                       [weakSelf refresh:nil];
                   });
}

@end

bool ms_action_binding_regression_test(void) {
    @autoreleasepool {
        NSDictionary *chrome = @{
            @"groupId" : @"/Applications/Google Chrome.app",
            @"name" : @"Google Chrome"
        };
        NSDictionary *orbStack =
            @{@"groupId" : @"/Applications/OrbStack.app", @"name" : @"OrbStack"};
        NSButton *button = [[NSButton alloc] initWithFrame:NSZeroRect];
        button.identifier = chrome[@"groupId"];
        button.tag = 0;

        NSArray *reorderedItems = @[ orbStack, chrome ];
        NSDictionary *selected = MSItemForActionButton(reorderedItems, button, @"groupId");
        return [selected[@"groupId"] isEqualToString:chrome[@"groupId"]];
    }
}

bool ms_port_action_binding_regression_test(void) {
    @autoreleasepool {
        NSDictionary *node = @{@"id" : @"42:3000", @"processName" : @"node"};
        NSDictionary *python = @{@"id" : @"84:8000", @"processName" : @"python"};
        NSButton *button = [[NSButton alloc] initWithFrame:NSZeroRect];
        button.identifier = node[@"id"];
        button.tag = 0;

        NSArray *reorderedItems = @[ python, node ];
        NSDictionary *selected = MSItemForActionButton(reorderedItems, button, @"id");
        return [selected[@"id"] isEqualToString:node[@"id"]];
    }
}

bool ms_automatic_refresh_visibility_regression_test(void) {
    return MSAutomaticRefreshAllowed(YES, NO, NO) &&
           !MSAutomaticRefreshAllowed(NO, NO, NO) &&
           !MSAutomaticRefreshAllowed(YES, YES, NO) &&
           !MSAutomaticRefreshAllowed(YES, NO, YES);
}

bool ms_stale_refresh_result_regression_test(void) {
    NSUInteger currentGeneration = 12;
    MSMonitorMode currentMode = MSMonitorModeMemory;
    BOOL acceptsCurrent =
        MSRefreshResultIsCurrent(12, currentGeneration, MSMonitorModeMemory, currentMode);
    BOOL rejectsOldGeneration =
        !MSRefreshResultIsCurrent(11, currentGeneration, MSMonitorModeMemory, currentMode);
    BOOL rejectsOldMode =
        !MSRefreshResultIsCurrent(12, currentGeneration, MSMonitorModePorts, currentMode);
    return acceptsCurrent && rejectsOldGeneration && rejectsOldMode;
}

bool ms_table_mode_switch_regression_test(void) {
    @autoreleasepool {
        MSMemorySentryDelegate *delegate = [[MSMemorySentryDelegate alloc] init];
        delegate.tableView = [[NSTableView alloc] initWithFrame:NSZeroRect];
        NSArray<NSString *> *memoryIdentifiers =
            @[ @"rank", @"app", @"memory", @"footprint", @"processes", @"share", @"actions" ];
        NSArray<NSString *> *portIdentifiers =
            @[ @"port", @"portProcess", @"pid", @"address", @"portActions", @"portSpacer1",
               @"portSpacer2" ];

        for (NSInteger iteration = 0; iteration < 100; iteration += 1) {
            for (NSNumber *modeNumber in @[ @(MSMonitorModePorts), @(MSMonitorModeMemory) ]) {
                MSMonitorMode mode = (MSMonitorMode)modeNumber.integerValue;
                [delegate configureTableForMode:mode];
                NSArray<NSString *> *expected =
                    mode == MSMonitorModeMemory ? memoryIdentifiers : portIdentifiers;
                NSMutableArray<NSString *> *actual = [NSMutableArray array];
                for (NSTableColumn *column in delegate.tableView.tableColumns) {
                    if (!column.hidden) {
                        [actual addObject:column.identifier];
                    }
                }
                if (![actual isEqualToArray:expected]) {
                    return false;
                }
            }
        }
        return true;
    }
}

int ms_run_app(void) {
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        MSMemorySentryDelegate *delegate = [[MSMemorySentryDelegate alloc] init];
        application.delegate = delegate;
        [application run];
        (void)delegate;
    }
    return 0;
}
