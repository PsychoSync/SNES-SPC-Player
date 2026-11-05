#import "ROMGenerator.h"
#import <unistd.h>
#import <time.h>

/* Quotes text as a JSON string. Characters outside printable ASCII are written as \uXXXX. */
static NSString *JSONStringLiteral(NSString *text)
{
    NSMutableString *out = [NSMutableString stringWithString:@"\""];
    unsigned i, count = [text length];
    for (i = 0; i < count; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '"') {
            [out appendString:@"\\\""];
        } else if (c == '\\') {
            [out appendString:@"\\\\"];
        } else if (c >= 0x20 && c <= 0x7E) {
            [out appendFormat:@"%c", (char)c];
        } else {
            [out appendFormat:@"\\u%04X", (unsigned)c];
        }
    }
    [out appendString:@"\""];
    return out;
}

@implementation ROMGenerator

+ (BOOL)isPython3:(NSString *)path
{
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:path]) {
        return NO;
    }
    NSTask *task = [[[NSTask alloc] init] autorelease];
    [task setLaunchPath:path];
    [task setArguments:[NSArray arrayWithObjects:@"-c",
        @"import sys; sys.exit(0 if sys.version_info[0] >= 3 else 1)", nil]];
    [task setStandardOutput:[NSFileHandle fileHandleWithNullDevice]];
    [task setStandardError:[NSFileHandle fileHandleWithNullDevice]];
    BOOL ok = NO;
    @try {
        [task launch];
        [task waitUntilExit];
        ok = [task terminationStatus] == 0;
    }
    @catch (NSException *exception) {
        ok = NO;
    }
    return ok;
}

+ (NSString *)findPython3
{
    NSMutableArray *candidates = [NSMutableArray array];
    NSString *configured = [[NSUserDefaults standardUserDefaults] stringForKey:@"PythonPath"];
    if (configured != nil) {
        [candidates addObject:configured];
    }
    [candidates addObjectsFromArray:[NSArray arrayWithObjects:
        @"/usr/local/bin/python3", @"/opt/local/bin/python3", @"/opt/homebrew/bin/python3",
        @"/usr/bin/python3", nil]];

    NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey:@"PATH"];
    if (path != nil) {
        NSEnumerator *entries = [[path componentsSeparatedByString:@":"] objectEnumerator];
        NSString *entry;
        while ((entry = [entries nextObject]) != nil) {
            if ([entry length] > 0) {
                [candidates addObject:[entry stringByAppendingPathComponent:@"python3"]];
            }
        }
    }

    unsigned i;
    for (i = 0; i < [candidates count]; i++) {
        NSString *candidate = [candidates objectAtIndex:i];
        if ([self isPython3:candidate]) {
            return candidate;
        }
    }
    return nil;
}

+ (NSString *)manifestJSONForBanks:(NSArray *)banks names:(NSArray *)names
{
    NSMutableString *json = [NSMutableString stringWithString:@"{\"banks\": ["];
    unsigned b, p;
    for (b = 0; b < [banks count]; b++) {
        if (b > 0) {
            [json appendString:@", "];
        }
        [json appendString:@"["];
        NSArray *paths = [banks objectAtIndex:b];
        for (p = 0; p < [paths count]; p++) {
            if (p > 0) {
                [json appendString:@", "];
            }
            [json appendString:JSONStringLiteral([paths objectAtIndex:p])];
        }
        [json appendString:@"]"];
    }
    [json appendString:@"], \"names\": ["];
    for (b = 0; b < [names count]; b++) {
        if (b > 0) {
            [json appendString:@", "];
        }
        [json appendString:JSONStringLiteral([names objectAtIndex:b])];
    }
    [json appendString:@"]}"];
    return json;
}

+ (NSString *)lastLineOfData:(NSData *)data
{
    NSString *text = [[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] autorelease];
    if (text == nil) {
        return @"";
    }
    NSArray *lines = [text componentsSeparatedByString:@"\n"];
    unsigned i = [lines count];
    while (i-- > 0) {
        NSString *line = [lines objectAtIndex:i];
        if ([line length] > 0) {
            return line;
        }
    }
    return @"";
}

+ (NSString *)generateWithDirectory:(NSString *)directory
                              banks:(NSArray *)banks
                              names:(NSArray *)names
                             output:(NSString *)output
                         resolution:(int)resolution
                              hirom:(BOOL)hirom
{
    NSString *manifestPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"rombank-%d-%d.json", (int)getpid(), (int)time(NULL)]];
    NSData *manifestData = [[self manifestJSONForBanks:banks names:names] dataUsingEncoding:NSUTF8StringEncoding];
    if (![manifestData writeToFile:manifestPath atomically:YES]) {
        return @"Could not write manifest.";
    }

    NSString *message = nil;
    NSString *python = [self findPython3];
    if (python == nil) {
        message = @"Could not find python3. Set the PythonPath default to a Python 3 executable.";
    } else {
        NSMutableArray *arguments = [NSMutableArray arrayWithObjects:
            [directory stringByAppendingPathComponent:@"tools/build_rom.py"],
            @"--manifest", manifestPath,
            @"--output", output,
            @"--resolution", [NSString stringWithFormat:@"%d", resolution], nil];
        if (hirom) {
            [arguments addObject:@"--hirom"];
        }

        NSMutableDictionary *environment = [NSMutableDictionary dictionaryWithDictionary:
            [[NSProcessInfo processInfo] environment]];
        NSString *oldPath = [environment objectForKey:@"PATH"];
        [environment setObject:[@"/usr/local/bin:/opt/homebrew/bin:" stringByAppendingString:
            (oldPath != nil ? oldPath : @"/usr/bin:/bin")] forKey:@"PATH"];

        NSPipe *pipe = [NSPipe pipe];
        NSTask *task = [[[NSTask alloc] init] autorelease];
        [task setLaunchPath:python];
        [task setArguments:arguments];
        [task setCurrentDirectoryPath:directory];
        [task setEnvironment:environment];
        [task setStandardOutput:pipe];
        [task setStandardError:pipe];
        @try {
            [task launch];
            NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
            [task waitUntilExit];
            NSString *lastLine = [self lastLineOfData:data];
            message = ([task terminationStatus] == 0)
                ? lastLine
                : [NSString stringWithFormat:@"Build failed: %@", lastLine];
        }
        @catch (NSException *exception) {
            message = [NSString stringWithFormat:@"Could not start python3: %@", [exception reason]];
        }
    }

    [[NSFileManager defaultManager] removeFileAtPath:manifestPath handler:nil];
    return message;
}

@end
