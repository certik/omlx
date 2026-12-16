// oMLX Menu: a menu bar app that starts and stops the oMLX server of this
// checkout (`pixi run serve`), shows its status and quits. Built by
// `pixi run menubar` without Xcode; see build.sh.
#import <AppKit/AppKit.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;

typedef NS_ENUM(NSInteger, ServerState) { ServerStopped, ServerStarting, ServerRunning, ServerStopping };

@interface AppDelegate : NSObject <NSApplicationDelegate, NSMenuDelegate>
@property(strong) NSStatusItem *item;
@property(copy) NSString *repo, *pixi, *logPath;
@property NSInteger port;
@property ServerState state;
@property(strong) NSDictionary *health;  // last /health reply, nil when unreachable
@property pid_t child;                   // our `pixi run serve`, 0 if we did not start one
@property(strong) dispatch_source_t childWatch;
@property(strong) NSDate *stopRequested;
@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    self.repo = info[@"OMLXRepository"];
    self.pixi = info[@"OMLXPixi"];
    self.port = [info[@"OMLXPort"] integerValue] ?: 8000;
    NSString *logs = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/oMLX Menu"];
    [NSFileManager.defaultManager createDirectoryAtPath:logs withIntermediateDirectories:YES attributes:nil error:nil];
    self.logPath = [logs stringByAppendingPathComponent:@"server.log"];

    self.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    NSImage *icon = [NSImage imageWithSystemSymbolName:@"brain" accessibilityDescription:@"oMLX"];
    icon.template = YES;
    self.item.button.image = icon;
    self.item.menu = [NSMenu new];
    self.item.menu.delegate = self;

    [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(poll) userInfo:nil repeats:YES];
    [self poll];
}

#pragma mark - Status

- (NSString *)baseURL {
    return [NSString stringWithFormat:@"http://127.0.0.1:%ld", (long)self.port];
}

- (void)poll {
    NSURL *url = [NSURL URLWithString:[self.baseURL stringByAppendingString:@"/health"]];
    NSURLRequest *req = [NSURLRequest requestWithURL:url cachePolicy:NSURLRequestReloadIgnoringCacheData timeoutInterval:1.5];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSDictionary *health = nil;
        if (data && [(NSHTTPURLResponse *)resp statusCode] == 200) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            if ([json isKindOfClass:NSDictionary.class]) health = json;
        }
        dispatch_async(dispatch_get_main_queue(), ^{ [self updateWithHealth:health]; });
    }] resume];
}

- (void)updateWithHealth:(NSDictionary *)health {
    self.health = health;
    if (self.state == ServerStopping) {
        if (!health && self.child == 0) self.state = ServerStopped;
        else if ([self.stopRequested timeIntervalSinceNow] < -20) [self signalServer:SIGKILL];
    } else if (health) {
        self.state = ServerRunning;
    } else {
        self.state = self.child ? ServerStarting : ServerStopped;
    }
    self.item.button.appearsDisabled = self.state != ServerRunning;
}

- (NSString *)stateText {
    switch (self.state) {
        case ServerStopped: return @"Stopped";
        case ServerStarting: return @"Starting…";
        case ServerStopping: return @"Stopping…";
        case ServerRunning: {
            NSString *who = self.child ? @"" : @", started elsewhere";
            return [NSString stringWithFormat:@"Running (PID %@%@)", self.health[@"pid"], who];
        }
    }
}

- (NSString *)version {
    NSString *path = [self.repo stringByAppendingPathComponent:@"omlx/_version.py"];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
    NSArray *parts = [text componentsSeparatedByString:@"\""];
    return parts.count >= 2 ? parts[1] : @"?";
}

#pragma mark - Menu

- (NSMenuItem *)label:(NSString *)title {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    item.enabled = NO;
    return item;
}

- (NSMenuItem *)action:(NSString *)title selector:(SEL)sel key:(NSString *)key enabled:(BOOL)enabled {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:enabled ? sel : nil keyEquivalent:key];
    item.target = self;
    return item;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    [menu removeAllItems];
    BOOL running = self.state == ServerRunning;
    [menu addItem:[self label:[NSString stringWithFormat:@"oMLX %@", self.version]]];
    [menu addItem:[self label:[NSString stringWithFormat:@"Server: %@", self.stateText]]];
    if (running) {
        NSDictionary *pool = self.health[@"engine_pool"];
        double gb = [pool[@"current_model_memory"] doubleValue] / 1e9;
        [menu addItem:[self label:[NSString stringWithFormat:@"%@: %@ of %@ models loaded, %.1f GB",
                                                            self.baseURL, pool[@"loaded_count"], pool[@"model_count"], gb]]];
        [menu addItem:[self label:[NSString stringWithFormat:@"Default model: %@", self.health[@"default_model"]]]];
    }
    [menu addItem:NSMenuItem.separatorItem];
    if (self.state == ServerStopped)
        [menu addItem:[self action:@"Start Server" selector:@selector(startServer) key:@"s" enabled:YES]];
    else
        [menu addItem:[self action:@"Stop Server" selector:@selector(stopServer) key:@"s"
                           enabled:self.state != ServerStopping]];
    [menu addItem:[self action:@"Open Chat" selector:@selector(openChat) key:@"c" enabled:running]];
    [menu addItem:[self action:@"Open Dashboard" selector:@selector(openDashboard) key:@"d" enabled:running]];
    [menu addItem:[self action:@"Open Server Log" selector:@selector(openLog) key:@"l" enabled:YES]];
    [menu addItem:NSMenuItem.separatorItem];
    [menu addItem:[self action:@"Quit oMLX Menu" selector:@selector(quit) key:@"q" enabled:YES]];
}

- (void)openChat {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[self.baseURL stringByAppendingString:@"/admin/chat"]]];
}

- (void)openDashboard {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[self.baseURL stringByAppendingString:@"/admin/dashboard"]]];
}

- (void)openLog {
    if (![NSFileManager.defaultManager fileExistsAtPath:self.logPath])
        [NSData.data writeToFile:self.logPath atomically:YES];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:self.logPath]];
}

#pragma mark - Server process

- (void)startServer {
    NSString *manifest = [self.repo stringByAppendingPathComponent:@"pixi.toml"];
    const char *argv[] = {self.pixi.UTF8String, "run", "--manifest-path", manifest.UTF8String, "serve", NULL};
    posix_spawn_file_actions_t files;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_addopen(&files, STDIN_FILENO, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addopen(&files, STDOUT_FILENO, self.logPath.fileSystemRepresentation,
                                     O_WRONLY | O_CREAT | O_APPEND, 0644);
    posix_spawn_file_actions_adddup2(&files, STDOUT_FILENO, STDERR_FILENO);
    posix_spawnattr_t attr;
    posix_spawnattr_init(&attr);
    posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETPGROUP);  // own group: stop it as a whole
    posix_spawnattr_setpgroup(&attr, 0);
    pid_t pid = 0;
    int rc = posix_spawn(&pid, argv[0], &files, &attr, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&attr);
    if (rc != 0) {
        NSAlert *alert = [NSAlert new];
        alert.messageText = @"Could not start the oMLX server";
        alert.informativeText = [NSString stringWithFormat:@"%s: %s", argv[0], strerror(rc)];
        [alert runModal];
        return;
    }
    self.child = pid;
    self.state = ServerStarting;
    self.childWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(self.childWatch, ^{
        waitpid(pid, NULL, 0);
        dispatch_source_cancel(self.childWatch);
        self.childWatch = nil;
        self.child = 0;
        [self poll];
    });
    dispatch_resume(self.childWatch);
}

- (void)signalServer:(int)sig {
    pid_t serverPid = [self.health[@"pid"] intValue];
    if (serverPid > 0) kill(serverPid, sig);
    if (self.child > 0) kill(-self.child, sig);
}

- (void)stopServer {
    self.state = ServerStopping;
    self.stopRequested = [NSDate date];
    [self signalServer:SIGTERM];
}

- (void)quit {
    if (self.child == 0) {
        [NSApp terminate:nil];
        return;
    }
    [self stopServer];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20];
    while (self.child && [deadline timeIntervalSinceNow] > 0)
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    if (self.child) kill(-self.child, SIGKILL);
    [NSApp terminate:nil];
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        AppDelegate *delegate = [AppDelegate new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
