#import <Foundation/Foundation.h>
#import <unistd.h>
#import "Layout.h"
#import "Song.h"
#import "BankStore.h"
#import "ROMGenerator.h"

/* The 10.4 SDK defines check() as an assertion macro, so this helper must not use that name. */
#undef check

static int failures = 0;
static int checks = 0;

static void check(BOOL condition, NSString *name)
{
    checks++;
    if (!condition) {
        failures++;
        fprintf(stderr, "FAIL: %s\n", [name UTF8String]);
    }
}

/* Writes a minimal ID666 header with the given text fields. Only the bytes Song reads are set. */
static void writeSPC(NSString *path, NSString *title, NSString *game, NSString *artist)
{
    NSMutableData *data = [NSMutableData dataWithLength:0x100];
    unsigned char *bytes = [data mutableBytes];
    memcpy(bytes, "SNES-SPC700 Sound File Data v0.30", 33);
    bytes[0x23] = 0x1A;

    NSData *t = [title dataUsingEncoding:NSISOLatin1StringEncoding];
    NSData *g = [game dataUsingEncoding:NSISOLatin1StringEncoding];
    NSData *a = [artist dataUsingEncoding:NSISOLatin1StringEncoding];
    memcpy(bytes + 0x2E, [t bytes], [t length] < 32 ? [t length] : 32);
    memcpy(bytes + 0x4E, [g bytes], [g length] < 32 ? [g length] : 32);
    memcpy(bytes + 0xB1, [a bytes], [a length] < 32 ? [a length] : 32);
    [data writeToFile:path atomically:YES];
}

static void testSongParsing(NSString *dir)
{
    NSString *path = [dir stringByAppendingPathComponent:@"tagged.spc"];
    writeSPC(path, @"Test Song", @"Test Game", @"Test Artist");
    Song *song = [[Song alloc] initWithPath:path];
    check([[song title] isEqualToString:@"Test Song"], @"title is read from ID666 header");
    check([[song game] isEqualToString:@"Test Game"], @"game is read from ID666 header");
    check([[song artist] isEqualToString:@"Test Artist"], @"artist is read from ID666 header");
    check([[song fileName] isEqualToString:@"tagged.spc"], @"fileName keeps the extension");
    unichar dashChar = 0x2014;
    NSString *dash = [NSString stringWithCharacters:&dashChar length:1];
    check([[song detail] isEqualToString:
        [NSString stringWithFormat:@"Test Artist %@ Test Game", dash]],
        @"detail joins artist and game with an em dash");
    [song release];

    NSString *untagged = [dir stringByAppendingPathComponent:@"Plain Name.spc"];
    [@"not an spc" writeToFile:untagged atomically:YES];
    song = [[Song alloc] initWithPath:untagged];
    check([[song title] isEqualToString:@"Plain Name"], @"invalid file falls back to name without extension");
    check([[song artist] length] == 0, @"invalid file has no artist");
    [song release];
}

static void testBankNameSanitizing(void)
{
    check([[BankStore sanitizedBankName:@"ab\"cd<e"] isEqualToString:@"abcde"],
        @"disallowed characters are removed");
    check([[BankStore sanitizedBankName:@"Bank 1-A"] isEqualToString:@"Bank 1-A"],
        @"allowed characters are kept");
    NSString *longName = @"ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    check([[BankStore sanitizedBankName:longName] length] == BANK_NAME_LIMIT,
        @"names are truncated to the limit");
}

static void testManifestJSON(void)
{
    unichar eAcute = 0xE9;
    NSString *accented = [NSString stringWithFormat:@"/tmp/caf%@.spc",
        [NSString stringWithCharacters:&eAcute length:1]];
    NSArray *banks = [NSArray arrayWithObjects:
        [NSArray arrayWithObjects:@"/tmp/a \"b\".spc", @"/tmp/c\\d.spc", nil],
        [NSArray array],
        [NSArray arrayWithObject:accented],
        nil];
    NSArray *names = [NSArray arrayWithObjects:@"One", @"Two\"", @"Three", nil];
    NSString *json = [ROMGenerator manifestJSONForBanks:banks names:names];
    NSString *expected = @"{\"banks\": [[\"/tmp/a \\\"b\\\".spc\", \"/tmp/c\\\\d.spc\"], [], [\"/tmp/caf\\u00E9.spc\"]], "
        @"\"names\": [\"One\", \"Two\\\"\", \"Three\"]}";
    check([json isEqualToString:expected], @"manifest JSON escapes quotes, backslashes and non-ASCII");
}

static void testAddSongPaths(NSString *dir)
{
    NSString *sub = [dir stringByAppendingPathComponent:@"songs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:sub attributes:nil];
    NSArray *names = [NSArray arrayWithObjects:@"b.spc", @"a10.spc", @"A.spc", @"a2.spc", @"notes.txt", nil];
    NSMutableArray *paths = [NSMutableArray array];
    unsigned i;
    for (i = 0; i < [names count]; i++) {
        NSString *p = [sub stringByAppendingPathComponent:[names objectAtIndex:i]];
        writeSPC(p, @"T", @"G", @"A");
        [paths addObject:p];
    }

    BankStore *store = [[BankStore alloc] initWithDelegate:nil];
    [store addSongPaths:paths toBank:0];
    NSArray *songs = [store songsForBank:0];
    check([songs count] == 4, @"non-SPC files are skipped");
    check([[[songs objectAtIndex:0] fileName] isEqualToString:@"A.spc"],
        @"songs sort case-insensitively");
    check([[[songs objectAtIndex:1] fileName] isEqualToString:@"a2.spc"],
        @"songs sort numerically within names");
    check([[[songs objectAtIndex:3] fileName] isEqualToString:@"b.spc"],
        @"last song sorts last");

    [store addSongPaths:paths toBank:0];
    check([[store songsForBank:0] count] == 4, @"duplicate paths are not added twice");

    NSMutableArray *many = [NSMutableArray array];
    for (i = 0; i < 25; i++) {
        NSString *p = [sub stringByAppendingPathComponent:
            [NSString stringWithFormat:@"many%02u.spc", i]];
        writeSPC(p, @"T", @"G", @"A");
        [many addObject:p];
    }
    [store addSongPaths:many toBank:1];
    check([[store songsForBank:1] count] == MAX_BANK_SONGS, @"a bank is capped at MAX_BANK_SONGS");
    [store release];
}

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"rombank-selftest-%d", (int)getpid()]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir attributes:nil];

    check(SkinPurple() != nil && SkinDarkPurple() != nil && SkinGray() != nil,
        @"skin colours are created");
    testSongParsing(dir);
    testBankNameSanitizing();
    testManifestJSON();
    testAddSongPaths(dir);

    [[NSFileManager defaultManager] removeFileAtPath:dir handler:nil];

    printf("%d checks, %d failures\n", checks, failures);
    [pool release];
    return failures == 0 ? 0 : 1;
}
