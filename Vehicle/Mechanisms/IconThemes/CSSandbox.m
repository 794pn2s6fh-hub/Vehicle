// SPDX-License-Identifier: GPL-3.0-only
//  CSSandbox.m
#import "CSSandbox.h"
#import "Vehicle-Swift.h"

int64_t CSGrantAccess(NSString *path, NSString **method) {
    if (method) *method = @"hotd0g";
    return [VehicleIconThemeAccess grant:path] ? 0 : -1;
}
void CSReleaseGrant(int64_t handle) { (void)handle; }
NSArray<NSString *> *CSArguments(void) { return @[]; }
NSArray<NSString *> *CSEntitledAppGroups(void) { return @[]; }
NSString *CSResolvedAppGroup(void) { return nil; }
