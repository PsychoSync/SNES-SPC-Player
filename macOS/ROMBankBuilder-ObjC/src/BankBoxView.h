#import <Cocoa/Cocoa.h>
#import "BankStore.h"

@protocol BankBoxDelegate
- (void)bankBoxRequestedChooseSongs:(int)bank;
@end

/* A bank's song list: 19 striped rows, click to add or remove songs, and drag-and-drop. */
@interface BankBoxView : NSView {
    BankStore *store;
    int bank;
    id delegate;
    int hoverRow;
    BOOL targeted;
}

- (id)initWithFrame:(NSRect)frame store:(BankStore *)aStore bank:(int)aBank delegate:(id)aDelegate;

@end
