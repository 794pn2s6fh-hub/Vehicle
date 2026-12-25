#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Vehicle-facing entry points for the GestaltX Splork grant routes.
@interface VehicleSplorkAccess : NSObject
+ (int64_t)acquireMobileGestalt NS_SWIFT_NAME(acquireMobileGestalt());
+ (int64_t)acquireConfigurationProfiles NS_SWIFT_NAME(acquireConfigurationProfiles());
+ (void)releaseHandle:(int64_t)handle NS_SWIFT_NAME(releaseHandle(_:));
+ (NSString *)mobileGestaltErrorDescription:(int64_t)code NS_SWIFT_NAME(mobileGestaltErrorDescription(_:));
+ (NSString *)configurationErrorDescription:(int64_t)code NS_SWIFT_NAME(configurationErrorDescription(_:));
@end

NS_ASSUME_NONNULL_END
