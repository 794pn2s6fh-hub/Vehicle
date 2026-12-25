#ifndef Vehicle_bridge_h
#define Vehicle_bridge_h

#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UIKit/UIKit.h>
#import "Mechanisms/WorseQuery/bad_query.h"
#import "Mechanisms/WorseQuery/worse_query.h"
#import "Mechanisms/WorseQuery/pathleak.h"
#import "Mechanisms/Airlift/airlift.h"
#import "Mechanisms/Airlift/GrappaHelper.h"
#import "Mechanisms/Hotd0g/Hotd0gShim.h"
#import "Mechanisms/ContainerAccess/blob_swap.h"
#import "Mechanisms/Splork/VehicleSplorkAccess.h"
#import "Mechanisms/StatusBar/StatusBar.h"
#import "Mechanisms/IconThemes/CSStore.h"

typedef struct CF_BRIDGED_TYPE(id) __SecTask *SecTaskRef;
SecTaskRef _Nullable SecTaskCreateFromSelf(CFAllocatorRef _Nullable allocator) CF_RETURNS_RETAINED;
CFTypeRef _Nullable SecTaskCopyValueForEntitlement(
    SecTaskRef _Nonnull task,
    CFStringRef _Nonnull entitlement,
    CFErrorRef _Nullable * _Nullable error
) CF_RETURNS_RETAINED;

#endif
