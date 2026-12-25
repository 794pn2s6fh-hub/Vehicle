// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBar.h
//  Builds the raw `StatusBarOverrideData` blob SpringBoard reads from
//  /var/mobile/Library/SpringBoard/statusBarOverrides.
//
//  The struct layout is taken from leminlimez/Nugget (GPL-3.0). We fill it with
//  the real C compiler, so the bitfield packing matches SpringBoard's own ABI
//  on arm64 — no hand-packing like Nugget's cross-platform CLI needs.
//

#import <Foundation/Foundation.h>

#ifndef HD_SWIFT_NONISOLATED
#define HD_SWIFT_NONISOLATED __attribute__((swift_attr("nonisolated")))
#endif

NS_ASSUME_NONNULL_BEGIN

/// Plain, bitfield-free config the Swift layer fills in. A flag of 0 leaves that
/// part of the status bar untouched.
typedef struct {
    int overrideCarrier;          char carrier[100];          // primary cellular name
    int overrideSecondaryCarrier; char secondaryCarrier[100]; // secondary SIM name
    int overrideTime;             char timeText[64];          // clock text
    int overrideBattery;          int batteryCapacity;        // 0–100 on the battery
    int overrideBatteryDetailString; char batteryDetailString[150];
    int overrideGSMBars;          int gsmBars;                // 0–4 primary signal bars
    int overrideSecondaryGSMBars; int secondaryGsmBars;       // 0–4 secondary signal bars
    int overrideWiFiBars;         int wifiBars;               // 0–3 Wi-Fi bars
    int overrideBreadcrumb;       char breadcrumb[256];       // the "← app" crumb title
} VehicleStatusBarConfig;

/// Serialized `StatusBarOverrideData` for the given config, ready to write to
/// the statusBarOverrides file. An all-zero config yields a blob that overrides
/// nothing (i.e. clears any active override).
HD_SWIFT_NONISOLATED NSData *VehicleStatusBarOverrideData(VehicleStatusBarConfig config);

/// Size of the native struct, for sanity checks / diagnostics.
HD_SWIFT_NONISOLATED size_t VehicleStatusBarOverrideDataSize(void);

/// Debug helper: decode a statusBarOverrides blob into readable fields.
HD_SWIFT_NONISOLATED NSDictionary *VehicleStatusBarDescribe(NSData *data);

NS_ASSUME_NONNULL_END
