#import <Cocoa/Cocoa.h>
#import "BankStore.h"
#import "BankBoxView.h"

/* Owns the window and forwards user actions to the BankStore. Also the application delegate. */
@interface MainController : NSObject <BankStoreDelegate, BankBoxDelegate> {
    NSWindow *window;
    BankStore *store;
    NSTextField *nameFields[BANK_COUNT];
    NSTextField *countLabels[BANK_COUNT];
    BankBoxView *boxes[BANK_COUNT];
    NSTextField *totalLabel;
    NSTextField *messageLabel;
    NSButton *lowResolutionCheck;
    NSSegmentedControl *formatControl;
    NSButton *generateButton;
}

- (void)show;

@end
