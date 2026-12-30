#import "AFBRootListController.h"
#import <Preferences/PSSpecifier.h>
#import <Preferences/PSTableCell.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <dlfcn.h>
#include <sys/utsname.h>
#import "../AFBPrefs.h"
#import "../AFBLog.h"

#define AFBLogCopyMaxBytes (200 * 1024)

@interface LSApplicationProxy : NSObject
+ (instancetype)applicationProxyForIdentifier:(NSString *)identifier;
@property (nonatomic, readonly) NSString *localizedName;
@end

// The hardware, whether or not a face is enrolled
static BOOL AFBHasFaceID(void) {
    LAContext *context = [LAContext new];
    [context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:NULL];   // fills in biometryType
    return context.biometryType == LABiometryTypeFaceID;
}

// a button that keeps its symbol: iOS 27 drops it from the stock button cell
@interface AFBButtonCell : PSTableCell
@end

@implementation AFBButtonCell
@end

// a button with a red title, for what cannot be undone
@interface AFBDestructiveCell : PSTableCell
@end

@implementation AFBDestructiveCell
// here, as the cell paints its title again after it is made
- (void)layoutSubviews {
    [super layoutSubviews];
    self.textLabel.textColor = UIColor.systemRedColor;
    self.textLabel.highlightedTextColor = UIColor.systemRedColor;
}
@end

// Same canvas for every symbol, so the labels line up. "link" stands in for a symbol this iOS doesn't have.
static UIImage *AFBIcon(NSString *name, UIColor *color) {
    UIImage *symbol = [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19]]
        ?: [UIImage systemImageNamed:@"link"];
    symbol = [symbol imageWithTintColor:color renderingMode:UIImageRenderingModeAlwaysOriginal];
    return [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(29, 29)] imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGSize size = symbol.size;
        [symbol drawInRect:CGRectMake((29 - size.width) / 2, (29 - size.height) / 2, size.width, size.height)];
    }];
}

@implementation AFBRootListController {
    NSArray<PSSpecifier *> *_logRows;
    NSArray<PSSpecifier *> *_statsRows;
}

// the tweak icon above the name, in place of the title in the navigation bar
- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.titleView = [UIView new];
    UIImage *logo = [UIImage imageNamed:@"logo" inBundle:[NSBundle bundleForClass:self.class] compatibleWithTraitCollection:nil];
    CGFloat width = self.view.bounds.size.width;
    CGFloat top = logo ? 100 : 0;
    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, width, top + 56)];
    if (logo) {
        UIImageView *image = [[UIImageView alloc] initWithImage:logo];
        image.frame = CGRectMake((width - 88) / 2, 8, 88, 88);
        image.layer.cornerRadius = 20;
        image.clipsToBounds = YES;
        image.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
        [header addSubview:image];
    }
    UILabel *title = [[UILabel alloc] initWithFrame:CGRectMake(0, top, width, 44)];
    title.text = @"AntiFlashBang";
    title.font = [UIFont systemFontOfSize:30 weight:UIFontWeightBold];
    title.textAlignment = NSTextAlignmentCenter;
    title.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [header addSubview:title];
    self.table.tableHeaderView = header;
}

- (NSArray *)specifiers {
    if (!_specifiers) {
        // Load AltList before reading the plist: the `detail` class name is resolved while loading.
        dlopen(jbroot(@"/Library/Frameworks/AltList.framework/AltList").fileSystemRepresentation, RTLD_NOW);
        NSMutableArray *specs = [[self loadSpecifiersFromPlistName:@"Root" target:self] mutableCopy];
        NSMutableArray *logRows = [NSMutableArray array];
        NSMutableArray *statsRows = [NSMutableArray array];
        for (PSSpecifier *spec in specs) {
            NSString *symbol = spec.properties[@"symbol"];
            UIColor *color = [spec.identifier isEqualToString:@"clearLog"] ? UIColor.systemRedColor : UIColor.systemBlueColor;
            if (symbol) [spec setProperty:AFBIcon(symbol, color) forKey:@"iconImage"];
            if ([@[@"shareLog", @"copyLog", @"clearLog"] containsObject:spec.identifier]) [logRows addObject:spec];
            if ([@[@"dodged", @"topOffender"] containsObject:spec.identifier]) [statsRows addObject:spec];
        }
        _logRows = logRows;
        _statsRows = statsRows;
        if (![AFBPrefsLoad()[AFB_DEBUG_LOG] boolValue]) [specs removeObjectsInArray:logRows];
        NSNumber *stats = AFBPrefsLoad()[AFB_STATS];
        if (stats && !stats.boolValue) [specs removeObjectsInArray:statsRows];
        // "Tilt to brighten" needs Face ID: without it, drop the switch and the footer explaining it
        if (!AFBHasFaceID()) {
            for (PSSpecifier *spec in [specs copy]) {
                if ([spec.identifier isEqualToString:@"tiltSwitch"]) [specs removeObject:spec];
                else if ([spec.identifier isEqualToString:@"generalGroup"]) [spec removePropertyForKey:@"footerText"];
            }
        }
        _specifiers = specs;
    }
    return _specifiers;
}

// Write straight to the plist in jbroot (see AFBPrefs.h). AltList's app picker reads and writes through these two.
- (id)readPreferenceValue:(PSSpecifier *)specifier {
    return AFBPrefsLoad()[specifier.properties[@"key"]] ?: specifier.properties[@"default"];
}

- (void)setPreferenceValue:(id)value specifier:(PSSpecifier *)specifier {
    NSMutableDictionary *prefs = [AFBPrefsLoad() mutableCopy];
    prefs[specifier.properties[@"key"]] = value;
    NSString *path = AFBPrefsPath();
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent
                            withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![prefs writeToFile:path atomically:YES]) NSLog(@"[AntiFlashBang] couldn't write %@", path);

    if ([specifier.identifier isEqualToString:@"statsSwitch"]) {
        [self setRows:_statsRows visible:[value boolValue] afterID:@"statsSwitch"];
    } else if ([specifier.identifier isEqualToString:@"debugSwitch"]) {
        if (![value boolValue]) AFBLogFileClear();   // after the write above, so no process is still logging
        [self setRows:_logRows visible:[value boolValue] afterID:@"debugSwitch"];
    }
}

- (void)setRows:(NSArray<PSSpecifier *> *)rows visible:(BOOL)visible afterID:(NSString *)identifier {
    if (!rows.count) return;
    if (!visible) {
        [self removeContiguousSpecifiers:rows animated:YES];
    } else if (![self specifierForID:rows.firstObject.identifier]) {
        [self insertContiguousSpecifiers:rows afterSpecifier:[self specifierForID:identifier] animated:YES];
    }
}

#pragma mark - Stats

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadSpecifierID:@"dodged"];
    [self reloadSpecifierID:@"topOffender"];
}

- (NSString *)dodgedCount:(PSSpecifier *)specifier {
    NSInteger total = 0;
    for (NSNumber *count in [NSDictionary dictionaryWithContentsOfFile:AFBStatsPath()].allValues) total += count.integerValue;
    return @(total).stringValue;
}

- (NSString *)topOffender:(PSSpecifier *)specifier {
    NSDictionary<NSString *, NSNumber *> *stats = [NSDictionary dictionaryWithContentsOfFile:AFBStatsPath()];
    NSString *app = [stats keysSortedByValueUsingSelector:@selector(compare:)].lastObject;
    if (!app) return @"None yet";
    LSApplicationProxy *proxy = [(Class)NSClassFromString(@"LSApplicationProxy") applicationProxyForIdentifier:app];
    NSString *name = proxy.localizedName ?: app;
    return [NSString stringWithFormat:@"%@ (%@)", name, stats[app]];
}

#pragma mark - About

- (void)openURLString:(NSString *)string {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:string] options:@{} completionHandler:nil];
}

- (void)openSourceCode {
    [self openURLString:@"https://github.com/qnblackcat/AntiFlashBang"];
}

- (void)openTwitter {
    [self openURLString:@"https://x.com/t70438299"];
}

- (NSString *)tweakVersion:(PSSpecifier *)specifier {
    return @AFB_VERSION;
}

#pragma mark - Log

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

// nil (after telling the user) if there is nothing to send yet.
- (NSString *)debugLogForSending {
    NSString *log = AFBLogFileRead(AFBLogCopyMaxBytes);
    if (!log.length) {
        [self showAlertWithTitle:@"No log yet" message:@"Turn on Debug log, reproduce the problem, then try again."];
        return nil;
    }
    struct utsname system;
    uname(&system);
    NSString *header = [NSString stringWithFormat:@"AntiFlashBang debug log, iOS %@, %s\n", UIDevice.currentDevice.systemVersion, system.machine];
    return [header stringByAppendingString:log];
}

- (void)copyDebugLog {
    NSString *log = [self debugLogForSending];
    if (!log) return;
    UIPasteboard.generalPasteboard.string = log;
    [self showAlertWithTitle:@"Log copied" message:nil];
}

- (void)shareDebugLog {
    NSString *log = [self debugLogForSending];
    if (!log) return;
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"AntiFlashBang-debug-log.txt"]];
    if (![log writeToURL:url atomically:YES encoding:NSUTF8StringEncoding error:NULL]) {
        [self showAlertWithTitle:@"Couldn't write the log file" message:nil];
        return;
    }
    UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    sheet.popoverPresentationController.sourceView = self.view;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)clearDebugLog {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Delete the debug log?" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Delete" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        AFBLogFileClear();
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
