#import "Layout.h"

NSColor *SkinPurple(void)
{
    static NSColor *color = nil;
    if (color == nil) {
        color = [[NSColor colorWithCalibratedRed:0.42 green:0.30 blue:0.62 alpha:1.0] retain];
    }
    return color;
}

NSColor *SkinDarkPurple(void)
{
    static NSColor *color = nil;
    if (color == nil) {
        color = [[NSColor colorWithCalibratedRed:0.27 green:0.20 blue:0.42 alpha:1.0] retain];
    }
    return color;
}

NSColor *SkinGray(void)
{
    static NSColor *color = nil;
    if (color == nil) {
        color = [[NSColor colorWithCalibratedRed:0.58 green:0.57 blue:0.61 alpha:1.0] retain];
    }
    return color;
}
