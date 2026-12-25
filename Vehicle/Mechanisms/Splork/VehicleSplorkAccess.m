#import "VehicleSplorkAccess.h"
#import "GXHotd0gAccess.h"
#import "GXMGTokenAccess.h"
#import <dlfcn.h>

@implementation VehicleSplorkAccess

+ (int64_t)acquireMobileGestalt {
    NSString *path = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.mobilegestaltcache/Library/Caches/com.apple.MobileGestalt.plist";
    int64_t handle = [GXMGTokenAccess acquireForPath:path route:GXAccessRouteHotd0g];
    NSLog(@"(mg) Splork MobileGestalt grant: handle=%lld route=%@",
          (long long)handle, GXAccessRouteName(GXAccessRouteHotd0g));
    return handle;
}

+ (int64_t)acquireConfigurationProfiles {
    NSString *path = @"/private/var/containers/Shared/SystemGroup/systemgroup.com.apple.configurationprofiles/Library/ConfigurationProfiles";
    NSString *route = nil;
    NSDictionary<NSString *, id> *detail = nil;
    int64_t handle = [GXHotd0gAccess acquirePath:path route:&route detail:&detail];
    NSLog(@"(cn) Splork ConfigurationProfiles grant: handle=%lld route=%@ detail=%@",
          (long long)handle, route ?: @"none", detail ?: @{});
    return handle;
}

+ (void)releaseHandle:(int64_t)handle {
    if (handle < 0) return;
    typedef int (*SandboxExtensionRelease)(int64_t);
    SandboxExtensionRelease releaseExtension =
        (SandboxExtensionRelease)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
    if (releaseExtension) {
        releaseExtension(handle);
    } else {
        NSLog(@"[Splork] sandbox_extension_release is unavailable for handle=%lld",
              (long long)handle);
    }
}

+ (NSString *)mobileGestaltErrorDescription:(int64_t)code {
    return [GXMGTokenAccess descriptionForError:code];
}

+ (NSString *)configurationErrorDescription:(int64_t)code {
    return [GXHotd0gAccess descriptionForError:code];
}

@end
