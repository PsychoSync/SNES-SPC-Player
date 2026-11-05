#import <Cocoa/Cocoa.h>

@interface Song : NSObject {
    NSString *path;
    NSString *title;
    NSString *game;
    NSString *artist;
}

- (id)initWithPath:(NSString *)aPath;

- (NSString *)path;
- (NSString *)title;
- (NSString *)game;
- (NSString *)artist;
- (NSString *)fileName;
- (NSString *)detail;
- (NSString *)fullTags;

@end
