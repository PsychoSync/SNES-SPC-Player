#import <Foundation/Foundation.h>
#import "Layout.h"
#import "Song.h"

@protocol BankStoreDelegate
- (void)bankStoreDidChange;
@end

/* Holds the three song banks and runs the ROM generator on them. The delegate is not retained. */
@interface BankStore : NSObject {
    id delegate;
    NSMutableArray *banks;
    NSMutableArray *bankNames;
    NSString *message;
    BOOL lowResolution;
    BOOL useHiROM;
    BOOL building;
}

+ (NSString *)sanitizedBankName:(NSString *)text;

- (id)initWithDelegate:(id)aDelegate;

- (NSString *)projectDirectory;
- (NSArray *)songsForBank:(int)bank;
- (int)totalCount;
- (NSString *)bankNameForBank:(int)bank;
- (NSString *)displayNameForBank:(int)bank;
- (void)setBankName:(NSString *)name forBank:(int)bank;

- (NSString *)message;
- (void)setMessage:(NSString *)text;

- (BOOL)lowResolution;
- (void)setLowResolution:(BOOL)low;
- (BOOL)useHiROM;
- (void)setUseHiROM:(BOOL)hirom;
- (BOOL)isBuilding;

- (void)addSongPaths:(NSArray *)paths toBank:(int)bank;
- (void)removeSongAtIndex:(int)index fromBank:(int)bank;

/* Returns NO and sets the message when the build cannot start. */
- (BOOL)validateBuild;
- (void)buildToPath:(NSString *)output;

@end
