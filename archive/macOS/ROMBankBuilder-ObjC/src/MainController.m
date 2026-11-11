#import "MainController.h"
#import "Layout.h"

/* Content view with the origin at the top left, matching the Swift layout coordinates. */
@interface FlippedView : NSView {
}
@end

@implementation FlippedView

- (BOOL)isFlipped
{
    return YES;
}

- (void)drawRect:(NSRect)rect
{
    [[SkinGray() colorWithAlphaComponent:0.25] set];
    NSRectFill(rect);
}

@end

@interface MainController (Private)
- (void)buildWindow;
- (void)refresh;
- (NSTextField *)labelWithFrame:(NSRect)frame text:(NSString *)text size:(float)size bold:(BOOL)bold
                          color:(NSColor *)color alignment:(NSTextAlignment)alignment;
@end

@implementation MainController

- (id)init
{
    self = [super init];
    if (self == nil) {
        return nil;
    }
    store = [[BankStore alloc] initWithDelegate:self];
    [self buildWindow];
    [self refresh];
    return self;
}

- (void)dealloc
{
    [store release];
    [window release];
    [super dealloc];
}

- (void)show
{
    [window makeKeyAndOrderFront:self];
}

- (void)buildWindow
{
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, PANEL_WIDTH, PANEL_HEIGHT)
                                         styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask)
                                           backing:NSBackingStoreBuffered
                                             defer:NO];
    [window setTitle:@"SPC Player ROMbuilder"];
    [window setReleasedWhenClosed:NO];
    [window setAcceptsMouseMovedEvents:YES];
    [window center];

    FlippedView *content = [[[FlippedView alloc] initWithFrame:NSMakeRect(0, 0, PANEL_WIDTH, PANEL_HEIGHT)]
        autorelease];
    [window setContentView:content];

    float columnWidth = (PANEL_WIDTH - 2 * PANEL_PADDING - 2 * COLUMN_SPACING) / 3.0;
    NSColor *darkPurple = SkinDarkPurple();
    int i;
    for (i = 0; i < BANK_COUNT; i++) {
        float x = PANEL_PADDING + i * (columnWidth + COLUMN_SPACING);

        [content addSubview:[self labelWithFrame:NSMakeRect(x, 22, columnWidth, 16)
                                            text:@"customize bank name" size:10 bold:NO
                                           color:darkPurple alignment:NSCenterTextAlignment]];

        NSTextField *field = [[[NSTextField alloc] initWithFrame:NSMakeRect(x, 42, columnWidth, 24)] autorelease];
        [field setBezeled:YES];
        [field setBezelStyle:NSTextFieldRoundedBezel];
        [field setFont:[NSFont systemFontOfSize:12]];
        [field setAlignment:NSCenterTextAlignment];
        [field setTag:i];
        [field setDelegate:self];
        [[field cell] setPlaceholderString:[NSString stringWithFormat:@"BANK %d", i + 1]];
        [content addSubview:field];
        nameFields[i] = field;

        NSTextField *count = [self labelWithFrame:NSMakeRect(x, 70, columnWidth, 16)
                                             text:@"0 / 19 songs" size:10 bold:NO
                                            color:darkPurple alignment:NSCenterTextAlignment];
        [content addSubview:count];
        countLabels[i] = count;

        BankBoxView *box = [[[BankBoxView alloc]
            initWithFrame:NSMakeRect(x, 92, columnWidth, MAX_BANK_SONGS * BANK_ROW_HEIGHT)
                    store:store bank:i delegate:self] autorelease];
        [content addSubview:box];
        boxes[i] = box;
    }

    totalLabel = [self labelWithFrame:NSMakeRect(PANEL_PADDING, 448, 230, 18)
                                 text:@"" size:13 bold:YES color:[NSColor blackColor]
                            alignment:NSLeftTextAlignment];
    [content addSubview:totalLabel];

    messageLabel = [self labelWithFrame:NSMakeRect(PANEL_PADDING, 470, 230, 26)
                                   text:@"" size:10 bold:NO color:[NSColor darkGrayColor]
                              alignment:NSLeftTextAlignment];
    [[messageLabel cell] setWraps:YES];
    [content addSubview:messageLabel];

    lowResolutionCheck = [[[NSButton alloc] initWithFrame:NSMakeRect(PANEL_PADDING, 496, 230, 18)] autorelease];
    [lowResolutionCheck setButtonType:NSSwitchButton];
    [lowResolutionCheck setTitle:@"Low resolution 256 × 224 (Mode 1)"];
    [lowResolutionCheck setFont:[NSFont systemFontOfSize:11]];
    [lowResolutionCheck setTarget:self];
    [lowResolutionCheck setAction:@selector(lowResolutionChanged:)];
    [content addSubview:lowResolutionCheck];

    formatControl = [[[NSSegmentedControl alloc] initWithFrame:NSMakeRect(PANEL_PADDING, 516, 230, 24)]
        autorelease];
    [formatControl setSegmentCount:2];
    [formatControl setLabel:@"ExHiROM 8 MB" forSegment:0];
    [formatControl setLabel:@"HiROM 4 MB" forSegment:1];
    [formatControl setFont:[NSFont systemFontOfSize:11]];
    [formatControl setTarget:self];
    [formatControl setAction:@selector(formatChanged:)];
    [content addSubview:formatControl];

    generateButton = [[[NSButton alloc] initWithFrame:
        NSMakeRect(PANEL_WIDTH - PANEL_PADDING - 150, 470, 150, 26)] autorelease];
    [generateButton setBezelStyle:NSRoundedBezelStyle];
    [generateButton setTitle:@"Generate ROM"];
    [generateButton setKeyEquivalent:@"\r"];
    [generateButton setTarget:self];
    [generateButton setAction:@selector(generate:)];
    [content addSubview:generateButton];
}

- (NSTextField *)labelWithFrame:(NSRect)frame text:(NSString *)text size:(float)size bold:(BOOL)bold
                          color:(NSColor *)color alignment:(NSTextAlignment)alignment
{
    NSTextField *label = [[[NSTextField alloc] initWithFrame:frame] autorelease];
    [label setStringValue:text];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setFont:(bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size])];
    [label setTextColor:color];
    [label setAlignment:alignment];
    return label;
}

/* Updates every control from the store. Name fields are only rewritten when they differ, so typing is not disturbed. */
- (void)refresh
{
    BOOL busy = [store isBuilding];
    [totalLabel setStringValue:[NSString stringWithFormat:@"%d / %d songs total", [store totalCount], MAX_SONGS]];
    [messageLabel setStringValue:[store message]];

    [lowResolutionCheck setState:([store lowResolution] ? NSOnState : NSOffState)];
    [lowResolutionCheck setEnabled:!busy];
    [formatControl setSelectedSegment:([store useHiROM] ? 1 : 0)];
    [formatControl setEnabled:!busy];
    [generateButton setEnabled:(!busy && [[store songsForBank:0] count] > 0)];

    int i;
    for (i = 0; i < BANK_COUNT; i++) {
        NSString *name = [store bankNameForBank:i];
        if (![[nameFields[i] stringValue] isEqualToString:name]) {
            [nameFields[i] setStringValue:name];
        }
        [nameFields[i] setEnabled:!busy];
        [countLabels[i] setStringValue:[NSString stringWithFormat:@"%d / %d songs",
            (int)[[store songsForBank:i] count], MAX_BANK_SONGS]];
        [boxes[i] setNeedsDisplay:YES];
    }
}

- (void)bankStoreDidChange
{
    [self refresh];
}

- (void)controlTextDidChange:(NSNotification *)notification
{
    NSTextField *field = [notification object];
    [store setBankName:[field stringValue] forBank:[field tag]];
}

- (void)bankBoxRequestedChooseSongs:(int)bank
{
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    [panel setAllowsMultipleSelection:YES];
    [panel setCanChooseDirectories:NO];
    [panel setMessage:[NSString stringWithFormat:@"Selected songs are added to the end of %@.",
        [store displayNameForBank:bank]]];
    if ([panel runModalForTypes:[NSArray arrayWithObject:@"spc"]] != NSOKButton) {
        return;
    }
    [store addSongPaths:[panel filenames] toBank:bank];
}

- (void)lowResolutionChanged:(id)sender
{
    [store setLowResolution:([sender state] == NSOnState)];
}

- (void)formatChanged:(id)sender
{
    [store setUseHiROM:([sender selectedSegment] == 1)];
}

- (void)generate:(id)sender
{
    if (![store validateBuild]) {
        return;
    }
    NSSavePanel *save = [NSSavePanel savePanel];
    [save setRequiredFileType:@"sfc"];
    if ([save runModalForDirectory:NSHomeDirectory() file:@"spc-player.sfc"] != NSOKButton) {
        return;
    }
    [store buildToPath:[save filename]];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    return YES;
}

@end
