#import <Foundation/Foundation.h>

@interface ROMGenerator : NSObject

/* Runs tools/build_rom.py in directory and returns the last line of its output, or a failure message. */
+ (NSString *)generateWithDirectory:(NSString *)directory
                              banks:(NSArray *)banks
                              names:(NSArray *)names
                             output:(NSString *)output
                         resolution:(int)resolution
                              hirom:(BOOL)hirom;

+ (NSString *)manifestJSONForBanks:(NSArray *)banks names:(NSArray *)names;

/* Returns the first Python 3 executable found, or nil. */
+ (NSString *)findPython3;

@end
