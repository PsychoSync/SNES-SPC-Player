#import "BankBoxView.h"
#import "Layout.h"

#define ROW_TEXT_LEFT 8.0
#define REMOVE_BUTTON_SIZE 12.0

@interface BankBoxView (Private)
- (int)rowAtPoint:(NSPoint)point;
- (NSRect)removeButtonRectForRow:(int)row;
- (void)setHoverRow:(int)row;
- (void)updateHoverWithEvent:(NSEvent *)event;
- (void)drawSong:(Song *)song row:(int)row pale:(BOOL)pale hovering:(BOOL)hovering;
- (void)drawPlaceholder;
- (NSAttributedString *)attributedText:(NSString *)text size:(float)size bold:(BOOL)bold color:(NSColor *)color;
- (float)drawText:(NSString *)text x:(float)x top:(float)top size:(float)size bold:(BOOL)bold
            color:(NSColor *)color clipRight:(float)clipRight;
@end

@implementation BankBoxView

- (id)initWithFrame:(NSRect)frame store:(BankStore *)aStore bank:(int)aBank delegate:(id)aDelegate
{
    self = [super initWithFrame:frame];
    if (self == nil) {
        return nil;
    }
    store = aStore;
    bank = aBank;
    delegate = aDelegate;
    hoverRow = -1;
    targeted = NO;
    [self registerForDraggedTypes:[NSArray arrayWithObject:NSFilenamesPboardType]];
    [self addTrackingRect:[self bounds] owner:self userData:nil assumeInside:NO];
    return self;
}

- (BOOL)isFlipped
{
    return YES;
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (void)drawRect:(NSRect)rect
{
    NSRect bounds = [self bounds];
    NSArray *songs = [store songsForBank:bank];

    [SkinDarkPurple() set];
    NSRectFill(bounds);

    int row;
    for (row = 0; row < MAX_BANK_SONGS; row++) {
        BOOL pale = (row % 2 == 0);
        NSRect rowRect = NSMakeRect(4, row * BANK_ROW_HEIGHT + 1, bounds.size.width - 8, BANK_ROW_HEIGHT - 2);
        if (pale) {
            [[NSColor colorWithCalibratedWhite:1.0 alpha:0.94] set];
        } else {
            [SkinDarkPurple() set];
        }
        NSRectFill(rowRect);
        if (row < (int)[songs count]) {
            [self drawSong:[songs objectAtIndex:row] row:row pale:pale hovering:(row == hoverRow)];
        }
    }

    if ([songs count] == 0) {
        [self drawPlaceholder];
    }

    if (targeted) {
        [SkinPurple() set];
        NSFrameRectWithWidth(bounds, 2);
    } else {
        [[SkinDarkPurple() colorWithAlphaComponent:0.7] set];
        NSFrameRect(bounds);
    }
}

- (void)drawSong:(Song *)song row:(int)row pale:(BOOL)pale hovering:(BOOL)hovering
{
    float rowTop = row * BANK_ROW_HEIGHT;
    float top = rowTop + 3;
    float width = [self bounds].size.width;
    NSColor *ink = pale ? [NSColor colorWithCalibratedWhite:0.0 alpha:0.85] : [NSColor whiteColor];
    float rightLimit = width - (hovering ? 26 : 8);

    NSString *fileName = [song fileName];
    float fileWidth = [[self attributedText:fileName size:8 bold:NO color:ink] size].width;
    [self drawText:fileName x:rightLimit - fileWidth top:top size:8 bold:NO
             color:[ink colorWithAlphaComponent:0.7] clipRight:rightLimit];

    float x = ROW_TEXT_LEFT;
    float titleRight = rightLimit - fileWidth - 8;
    x += [self drawText:[song title] x:x top:top size:11 bold:YES color:ink clipRight:titleRight];

    NSString *detail = [song detail];
    if ([detail length] > 0) {
        [self drawText:detail x:x + 6 top:top size:10 bold:NO
                 color:[ink colorWithAlphaComponent:0.75] clipRight:titleRight];
    }

    if (hovering) {
        NSRect button = [self removeButtonRectForRow:row];
        [ink set];
        [[NSBezierPath bezierPathWithOvalInRect:button] fill];
        NSColor *background = pale ? [NSColor whiteColor] : SkinDarkPurple();
        NSBezierPath *cross = [NSBezierPath bezierPath];
        [cross setLineWidth:1.5];
        float inset = 3.5;
        [cross moveToPoint:NSMakePoint(NSMinX(button) + inset, NSMinY(button) + inset)];
        [cross lineToPoint:NSMakePoint(NSMaxX(button) - inset, NSMaxY(button) - inset)];
        [cross moveToPoint:NSMakePoint(NSMaxX(button) - inset, NSMinY(button) + inset)];
        [cross lineToPoint:NSMakePoint(NSMinX(button) + inset, NSMaxY(button) - inset)];
        [background set];
        [cross stroke];
    }
}

- (void)drawPlaceholder
{
    NSRect bounds = [self bounds];
    NSRect box = NSMakeRect((bounds.size.width - 200) / 2, (bounds.size.height - 40) / 2, 200, 40);
    [[NSColor colorWithCalibratedWhite:1.0 alpha:0.85] set];
    NSRectFill(box);
    [SkinDarkPurple() set];
    NSFrameRect(box);

    NSArray *lines = [NSArray arrayWithObjects:@"Click to add songs", @"or drop SPC files here", nil];
    int i;
    for (i = 0; i < [lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        float width = [[self attributedText:line size:10 bold:NO color:SkinDarkPurple()] size].width;
        [self drawText:line x:NSMidX(box) - width / 2 top:NSMinY(box) + 4 + i * 16 size:10 bold:NO
                 color:SkinDarkPurple() clipRight:NSMaxX(box)];
    }
}

- (NSAttributedString *)attributedText:(NSString *)text size:(float)size bold:(BOOL)bold color:(NSColor *)color
{
    NSFont *font = bold ? [NSFont boldSystemFontOfSize:size] : [NSFont systemFontOfSize:size];
    NSDictionary *attributes = [NSDictionary dictionaryWithObjectsAndKeys:
        font, NSFontAttributeName,
        color, NSForegroundColorAttributeName,
        nil];
    return [[[NSAttributedString alloc] initWithString:text attributes:attributes] autorelease];
}

/* Draws text clipped at clipRight and returns its width. */
- (float)drawText:(NSString *)text x:(float)x top:(float)top size:(float)size bold:(BOOL)bold
            color:(NSColor *)color clipRight:(float)clipRight
{
    NSAttributedString *string = [self attributedText:text size:size bold:bold color:color];
    float width = [string size].width;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(x, top - 3, clipRight - x, BANK_ROW_HEIGHT));
    [string drawAtPoint:NSMakePoint(x, top)];
    [NSGraphicsContext restoreGraphicsState];
    return width;
}

- (int)rowAtPoint:(NSPoint)point
{
    if (point.x < 0 || point.x >= [self bounds].size.width || point.y < 0) {
        return -1;
    }
    int row = (int)(point.y / BANK_ROW_HEIGHT);
    return row < MAX_BANK_SONGS ? row : -1;
}

- (NSRect)removeButtonRectForRow:(int)row
{
    float width = [self bounds].size.width;
    return NSMakeRect(width - 20, row * BANK_ROW_HEIGHT + 3, REMOVE_BUTTON_SIZE, REMOVE_BUTTON_SIZE);
}

- (void)setHoverRow:(int)row
{
    if (row != hoverRow) {
        hoverRow = row;
        [self setNeedsDisplay:YES];
    }
}

- (void)updateHoverWithEvent:(NSEvent *)event
{
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    int row = [self rowAtPoint:point];
    if (row >= (int)[[store songsForBank:bank] count]) {
        row = -1;
    }
    [self setHoverRow:row];
}

- (void)mouseEntered:(NSEvent *)event
{
    /* Taking first responder lets mouseMoved reach this view, unless a name field is being edited. */
    NSResponder *first = [[self window] firstResponder];
    if (![first isKindOfClass:[NSText class]]) {
        [[self window] makeFirstResponder:self];
    }
    [self updateHoverWithEvent:event];
}

- (void)mouseMoved:(NSEvent *)event
{
    [self updateHoverWithEvent:event];
}

- (void)mouseExited:(NSEvent *)event
{
    [self setHoverRow:-1];
}

- (void)mouseDown:(NSEvent *)event
{
    if ([store isBuilding]) {
        return;
    }
    NSPoint point = [self convertPoint:[event locationInWindow] fromView:nil];
    int row = [self rowAtPoint:point];
    if (row < 0) {
        return;
    }
    int count = (int)[[store songsForBank:bank] count];
    if (row >= count) {
        [delegate bankBoxRequestedChooseSongs:bank];
        return;
    }
    if (row == hoverRow && NSPointInRect(point, NSInsetRect([self removeButtonRectForRow:row], -4, -4))) {
        [store removeSongAtIndex:row fromBank:bank];
    }
}

- (NSDragOperation)draggingEntered:(id <NSDraggingInfo>)sender
{
    if ([store isBuilding]) {
        return NSDragOperationNone;
    }
    targeted = YES;
    [self setNeedsDisplay:YES];
    return NSDragOperationCopy;
}

- (void)draggingExited:(id <NSDraggingInfo>)sender
{
    targeted = NO;
    [self setNeedsDisplay:YES];
}

- (BOOL)performDragOperation:(id <NSDraggingInfo>)sender
{
    targeted = NO;
    [self setNeedsDisplay:YES];
    NSArray *paths = [[sender draggingPasteboard] propertyListForType:NSFilenamesPboardType];
    if (paths == nil) {
        return NO;
    }
    [store addSongPaths:paths toBank:bank];
    return YES;
}

@end
