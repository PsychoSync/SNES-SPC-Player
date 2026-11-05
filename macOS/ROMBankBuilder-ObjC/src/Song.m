#import "Song.h"

static NSString *ID666Text(const unsigned char *bytes, unsigned start, unsigned size)
{
    unsigned length = 0;
    while (length < size && bytes[start + length] != 0) {
        length++;
    }
    NSString *value = [[NSString alloc] initWithBytes:bytes + start
                                               length:length
                                             encoding:NSISOLatin1StringEncoding];
    if (value == nil) {
        value = @"";
    }
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    [value release];
    return [trimmed retain];
}

@implementation Song

- (id)initWithPath:(NSString *)aPath
{
    self = [super init];
    if (self == nil) {
        return nil;
    }

    path = [aPath copy];
    NSString *fallback = [[aPath lastPathComponent] stringByDeletingPathExtension];

    /* Offsets match snes-spc-player/tools/inspect_spc.py. */
    static const char signature[] = "SNES-SPC700 Sound File Data v0.30";
    unsigned signatureLength = sizeof(signature) - 1;

    NSData *data = [NSData dataWithContentsOfFile:aPath];
    BOOL valid = data != nil && [data length] >= 0x100
        && memcmp([data bytes], signature, signatureLength) == 0
        && ((const unsigned char *)[data bytes])[0x23] == 0x1A;

    if (!valid) {
        title = [fallback retain];
        game = [@"" retain];
        artist = [@"" retain];
        return self;
    }

    const unsigned char *bytes = [data bytes];
    NSString *songTitle = ID666Text(bytes, 0x2E, 32);
    title = [([songTitle length] > 0 ? songTitle : fallback) retain];
    [songTitle release];
    game = ID666Text(bytes, 0x4E, 32);
    artist = ID666Text(bytes, 0xB1, 32);

    return self;
}

- (void)dealloc
{
    [path release];
    [title release];
    [game release];
    [artist release];
    [super dealloc];
}

- (NSString *)path
{
    return path;
}

- (NSString *)title
{
    return title;
}

- (NSString *)game
{
    return game;
}

- (NSString *)artist
{
    return artist;
}

- (NSString *)fileName
{
    return [path lastPathComponent];
}

- (NSString *)detail
{
    NSMutableArray *parts = [NSMutableArray array];
    if ([artist length] > 0) {
        [parts addObject:artist];
    }
    if ([game length] > 0) {
        [parts addObject:game];
    }
    unichar dashChar = 0x2014;
    NSString *separator = [NSString stringWithFormat:@" %@ ",
        [NSString stringWithCharacters:&dashChar length:1]];
    return [parts componentsJoinedByString:separator];
}

- (NSString *)fullTags
{
    NSMutableArray *parts = [NSMutableArray array];
    if ([title length] > 0) {
        [parts addObject:title];
    }
    if ([artist length] > 0) {
        [parts addObject:artist];
    }
    if ([game length] > 0) {
        [parts addObject:game];
    }
    if ([[self fileName] length] > 0) {
        [parts addObject:[self fileName]];
    }
    return [parts componentsJoinedByString:@"\n"];
}

@end
