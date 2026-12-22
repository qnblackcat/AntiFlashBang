#import <Foundation/Foundation.h>
#import "AFBPrefs.h"

// AFBLog does nothing unless "Debug log" is on (Settings → AntiFlashBang). A macro, so the arguments are not
// evaluated while it is off. Each process writes its own file (up to AFBLogFileMaxBytes, rotated to <name>.1) in
// the first directory it can write to (see AFBLogDirectories); the Settings pane reads them all.

#define AFBLogFileMaxBytes (128 * 1024)

#define AFBLog(fmt, ...) do { if (AFBDebugEnabled()) AFBLogWrite(@"" fmt, ##__VA_ARGS__); } while (0)

BOOL AFBDebugEnabled(void);
void AFBLogWrite(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

// Every process's log merged by time, newest last, at most maxBytes characters.
NSString *AFBLogFileRead(NSUInteger maxBytes);
void AFBLogFileClear(void);
