#import <Cocoa/Cocoa.h>
#import "MainController.h"

static void buildMainMenu(void)
{
    NSMenu *bar = [[[NSMenu alloc] init] autorelease];
    NSMenuItem *appItem = [[[NSMenuItem alloc] init] autorelease];
    [bar addItem:appItem];

    NSMenu *appMenu = [[[NSMenu alloc] initWithTitle:@"ROMBankBuilder"] autorelease];
    NSMenuItem *quit = [[[NSMenuItem alloc] initWithTitle:@"Quit ROMBankBuilder"
                                                   action:@selector(terminate:)
                                            keyEquivalent:@"q"] autorelease];
    [appMenu addItem:quit];
    [appItem setSubmenu:appMenu];
    [NSApp setMainMenu:bar];
}

int main(int argc, const char *argv[])
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
    [NSApplication sharedApplication];
    buildMainMenu();

    MainController *controller = [[MainController alloc] init];
    [NSApp setDelegate:controller];
    [controller show];
    [NSApp activateIgnoringOtherApps:YES];
    [NSApp run];

    [pool release];
    return 0;
}
