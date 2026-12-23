#import <Foundation/Foundation.h>
#include <roothide.h>
#include <sys/stat.h>

// Settings live in a plist inside jbroot instead of going through cfprefsd: cfprefsd denies sandboxed processes
// (PassbookUIService, Wallet) the tweak's domain, but they can read files inside jbroot.

#define AFB_ENABLED      @"Enabled"
#define AFB_BLOCKED_APPS @"BlockedApps"
#define AFB_MAX_JUMP     @"MaxJump"
#define AFB_DEBUG_LOG    @"Debug"
#define AFB_ALLOW_BRIGHT @"AllowWhenBright"
#define AFB_BRIGHT_LEVEL @"BrightLevel"
#define AFB_STATS        @"Stats"
#define AFB_RAISE_WHEN_SHOWN @"RaiseWhenShown"

#define AFB_DEFAULT_MAX_JUMP 0.1f
#define AFB_DEFAULT_BRIGHT_LEVEL 0.8f

static inline NSString *AFBPrefsPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.qn.antiflashbang.plist");
}

// How many brightness requests were blocked, per bundle ID. Its own file, so that SpringBoard (the only writer)
// never races with Settings saving the plist above.
static inline NSString *AFBStatsPath(void) {
    return jbroot(@"/var/mobile/Library/Preferences/com.qn.antiflashbang.stats.plist");
}

// Posted by a process that blocked a pass sheet; SpringBoard counts it (those processes can't write the file).
#define AFB_PASS_BLOCKED_NOTIFICATION "com.qn.antiflashbang/blockedPass"

// Parsed again only when the file changed (the plist is written atomically, so every save is a new inode):
// changes in Settings apply at once without parsing on every brightness change.
static inline NSDictionary *AFBPrefsLoad(void) {
    static NSDictionary *cached;
    static struct stat cachedStat;
    NSString *path = AFBPrefsPath();
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) != 0) {
        cached = nil;
        return @{};
    }
    if (!cached || st.st_ino != cachedStat.st_ino || st.st_size != cachedStat.st_size ||
        st.st_mtimespec.tv_sec != cachedStat.st_mtimespec.tv_sec || st.st_mtimespec.tv_nsec != cachedStat.st_mtimespec.tv_nsec) {
        cached = [NSDictionary dictionaryWithContentsOfFile:path] ?: @{};
        cachedStat = st;
    }
    return cached;
}
