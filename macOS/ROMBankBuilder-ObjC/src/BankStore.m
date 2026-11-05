#import "BankStore.h"
#import "ROMGenerator.h"

static NSComparisonResult compareFileNames(id a, id b, void *context)
{
    return [[a lastPathComponent] compare:[b lastPathComponent]
                                  options:NSCaseInsensitiveSearch | NSNumericSearch];
}

@interface BankStore (Private)
- (void)notify;
- (void)runBuildJob:(NSDictionary *)job;
- (void)finishBuild:(NSString *)text;
- (BOOL)bank:(int)bank containsPath:(NSString *)path;
@end

@implementation BankStore

+ (NSString *)sanitizedBankName:(NSString *)text
{
    NSMutableString *out = [NSMutableString string];
    NSString *allowed = BANK_NAME_CHARACTERS;
    unsigned i, count = [text length];
    for (i = 0; i < count && (int)[out length] < BANK_NAME_LIMIT; i++) {
        unichar c = [text characterAtIndex:i];
        NSString *one = [NSString stringWithCharacters:&c length:1];
        if ([allowed rangeOfString:one].location != NSNotFound) {
            [out appendString:one];
        }
    }
    return out;
}

- (id)initWithDelegate:(id)aDelegate
{
    self = [super init];
    if (self == nil) {
        return nil;
    }

    delegate = aDelegate;
    banks = [[NSMutableArray alloc] init];
    int i;
    for (i = 0; i < BANK_COUNT; i++) {
        [banks addObject:[NSMutableArray array]];
    }
    bankNames = [[NSMutableArray alloc] initWithObjects:@"BANK 1", @"BANK 2", @"BANK 3", nil];
    message = [@"Add SPC files to BANK 1, then Generate ROM." retain];
    lowResolution = YES;
    useHiROM = NO;
    building = NO;
    return self;
}

- (void)dealloc
{
    [banks release];
    [bankNames release];
    [message release];
    [super dealloc];
}

- (NSString *)projectDirectory
{
    return [NSHomeDirectory() stringByAppendingPathComponent:@"SNES-SPC-Player/snes-mode5-interlace"];
}

- (NSArray *)songsForBank:(int)bank
{
    return [banks objectAtIndex:bank];
}

- (int)totalCount
{
    int total = 0;
    int i;
    for (i = 0; i < BANK_COUNT; i++) {
        total += (int)[[banks objectAtIndex:i] count];
    }
    return total;
}

- (NSString *)bankNameForBank:(int)bank
{
    return [bankNames objectAtIndex:bank];
}

- (NSString *)displayNameForBank:(int)bank
{
    NSString *trimmed = [[bankNames objectAtIndex:bank]
        stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        return [NSString stringWithFormat:@"BANK %d", bank + 1];
    }
    return trimmed;
}

- (void)setBankName:(NSString *)name forBank:(int)bank
{
    [bankNames replaceObjectAtIndex:bank withObject:[BankStore sanitizedBankName:name]];
    [self notify];
}

- (NSString *)message
{
    return message;
}

- (void)setMessage:(NSString *)text
{
    if (text != message) {
        [message release];
        message = [text copy];
    }
    [self notify];
}

- (BOOL)lowResolution
{
    return lowResolution;
}

/* Switches between 512 × 448 and 256 × 224. */
- (void)setLowResolution:(BOOL)low
{
    if (low == lowResolution) {
        return;
    }
    lowResolution = low;
    [self setMessage:low
        ? @"Resolution set to 256 × 224 (Mode 1)."
        : @"Resolution set to 512 × 448 (Mode 5)."];
}

- (BOOL)useHiROM
{
    return useHiROM;
}

- (void)setUseHiROM:(BOOL)hirom
{
    useHiROM = hirom;
    [self notify];
}

- (BOOL)isBuilding
{
    return building;
}

- (BOOL)bank:(int)bank containsPath:(NSString *)path
{
    NSEnumerator *songs = [[banks objectAtIndex:bank] objectEnumerator];
    Song *song;
    while ((song = [songs nextObject]) != nil) {
        if ([[song path] isEqualToString:path]) {
            return YES;
        }
    }
    return NO;
}

/* Appends SPC files to a bank, skipping duplicates and anything past the bank's limit. */
- (void)addSongPaths:(NSArray *)paths toBank:(int)bank
{
    NSMutableArray *spc = [NSMutableArray array];
    unsigned i;
    for (i = 0; i < [paths count]; i++) {
        NSString *path = [paths objectAtIndex:i];
        if ([[[path pathExtension] lowercaseString] isEqualToString:@"spc"]) {
            [spc addObject:path];
        }
    }
    [spc sortUsingFunction:compareFileNames context:NULL];

    NSMutableArray *list = [banks objectAtIndex:bank];
    int added = 0, duplicates = 0, overflow = 0, totalOverflow = 0;
    for (i = 0; i < [spc count]; i++) {
        NSString *path = [spc objectAtIndex:i];
        if ([self bank:bank containsPath:path]) {
            duplicates++;
        } else if ((int)[list count] >= MAX_BANK_SONGS) {
            overflow++;
        } else if ([self totalCount] >= MAX_SONGS) {
            totalOverflow++;
        } else {
            [list addObject:[[[Song alloc] initWithPath:path] autorelease]];
            added++;
        }
    }

    NSMutableArray *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%@: added %d %@.",
        [self displayNameForBank:bank], added, (added == 1 ? @"song" : @"songs")]];
    if (duplicates > 0) {
        [parts addObject:[NSString stringWithFormat:@"%d already in the bank.", duplicates]];
    }
    if (overflow > 0) {
        [parts addObject:[NSString stringWithFormat:@"The bank holds at most %d songs.", MAX_BANK_SONGS]];
    }
    if (totalOverflow > 0) {
        [parts addObject:[NSString stringWithFormat:@"The ROM holds at most %d songs in total.", MAX_SONGS]];
    }
    [self setMessage:[parts componentsJoinedByString:@" "]];
}

- (void)removeSongAtIndex:(int)index fromBank:(int)bank
{
    NSMutableArray *list = [banks objectAtIndex:bank];
    if (index < 0 || index >= (int)[list count]) {
        return;
    }
    NSString *text = [NSString stringWithFormat:@"Removed %@ from %@.",
        [[list objectAtIndex:index] title], [self displayNameForBank:bank]];
    [list removeObjectAtIndex:index];
    [self setMessage:text];
}

- (BOOL)validateBuild
{
    if (building) {
        return NO;
    }
    if ([[banks objectAtIndex:0] count] == 0) {
        [self setMessage:@"BANK 1 needs at least one song."];
        return NO;
    }
    if (useHiROM && [self totalCount] > HIROM_MAX_SONGS) {
        [self setMessage:[NSString stringWithFormat:
            @"HiROM holds at most %d songs. Remove songs or choose ExHiROM.", HIROM_MAX_SONGS]];
        return NO;
    }
    NSString *script = [[self projectDirectory] stringByAppendingPathComponent:@"tools/build_rom.py"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:script]) {
        [self setMessage:[NSString stringWithFormat:
            @"Generator not found at %@. Expected snes-mode5-interlace in ~/SNES-SPC-Player.", script]];
        return NO;
    }
    return YES;
}

- (void)buildToPath:(NSString *)output
{
    if (building) {
        return;
    }
    NSString *label = useHiROM ? @"HiROM" : @"ExHiROM";

    NSMutableArray *bankPaths = [NSMutableArray array];
    NSMutableArray *names = [NSMutableArray array];
    int b, s;
    for (b = 0; b < BANK_COUNT; b++) {
        NSMutableArray *paths = [NSMutableArray array];
        NSArray *songs = [banks objectAtIndex:b];
        for (s = 0; s < (int)[songs count]; s++) {
            [paths addObject:[[songs objectAtIndex:s] path]];
        }
        [bankPaths addObject:paths];
        [names addObject:[self displayNameForBank:b]];
    }

    NSDictionary *job = [NSDictionary dictionaryWithObjectsAndKeys:
        label, @"label",
        bankPaths, @"banks",
        names, @"names",
        output, @"output",
        [self projectDirectory], @"directory",
        [NSNumber numberWithInt:(lowResolution ? 224 : 448)], @"resolution",
        [NSNumber numberWithBool:useHiROM], @"hirom",
        nil];

    building = YES;
    [self setMessage:[NSString stringWithFormat:@"Building %@ ROM...", label]];
    [NSThread detachNewThreadSelector:@selector(runBuildJob:) toTarget:self withObject:job];
}

- (void)runBuildJob:(NSDictionary *)job
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    NSString *result = [ROMGenerator generateWithDirectory:[job objectForKey:@"directory"]
                                                     banks:[job objectForKey:@"banks"]
                                                     names:[job objectForKey:@"names"]
                                                    output:[job objectForKey:@"output"]
                                                resolution:[[job objectForKey:@"resolution"] intValue]
                                                     hirom:[[job objectForKey:@"hirom"] boolValue]];
    NSString *text = [NSString stringWithFormat:@"%@: %@", [job objectForKey:@"label"], result];
    [self performSelectorOnMainThread:@selector(finishBuild:) withObject:text waitUntilDone:NO];
    [pool release];
}

- (void)finishBuild:(NSString *)text
{
    building = NO;
    [self setMessage:text];
}

- (void)notify
{
    if (delegate != nil && [delegate respondsToSelector:@selector(bankStoreDidChange)]) {
        [delegate bankStoreDidChange];
    }
}

@end
