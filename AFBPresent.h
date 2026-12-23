#import <Foundation/Foundation.h>

// SpringBoard only; see AFBPresent.x. `raise` and `restore` run on the main queue.
void AFBPresentStart(NSString *app, dispatch_block_t raise, dispatch_block_t restore);
void AFBPresentStop(BOOL restore, NSString *reason);
void AFBPresentFrontApp(NSString *app);   // ends the watch if another app came to the front
