// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBar.m
//

#import "StatusBar.h"
#import <string.h>

// Layout from leminlimez/Nugget (src/cpp/status_setter.cpp), GPL-3.0.
struct StatusBarRawData {
    bool itemIsEnabled[46];
    char timeString[64];
    char shortTimeString[64];
    char dateString[256];
    int GSMSignalStrengthRaw;
    int secondaryGSMSignalStrengthRaw;
    int GSMSignalStrengthBars;
    int secondaryGSMSignalStrengthBars;
    char serviceString[100];
    char secondaryServiceString[100];
    char serviceCrossfadeString[100];
    char secondaryServiceCrossfadeString[100];
    char serviceImages[2][100];
    char operatorDirectory[1024];
    unsigned int serviceContentType;
    unsigned int secondaryServiceContentType;
    unsigned int cellLowDataModeActive : 1;
    unsigned int secondaryCellLowDataModeActive : 1;
    int WiFiSignalStrengthRaw;
    int WiFiSignalStrengthBars;
    unsigned int WiFiLowDataModeActive : 1;
    unsigned int dataNetworkType;
    unsigned int secondaryDataNetworkType;
    int batteryCapacity;
    unsigned int batteryState;
    char batteryDetailString[150];
    int bluetoothBatteryCapacity;
    int thermalColor;
    unsigned int thermalSunlightMode : 1;
    unsigned int slowActivity : 1;
    unsigned int syncActivity : 1;
    char activityDisplayId[256];
    unsigned int bluetoothConnected : 1;
    unsigned int displayRawGSMSignal : 1;
    unsigned int displayRawWiFiSignal : 1;
    unsigned int locationIconType : 1;
    unsigned int voiceControlIconType : 2;
    unsigned int quietModeInactive : 1;
    unsigned int tetheringConnectionCount;
    unsigned int batterySaverModeActive : 1;
    unsigned int deviceIsRTL : 1;
    unsigned int lock : 1;
    char breadcrumbTitle[256];
    char breadcrumbSecondaryTitle[256];
    char personName[100];
    unsigned int electronicTollCollectionAvailable : 1;
    unsigned int radarAvailable : 1;
    unsigned int WiFiLinkWarning : 1;
    unsigned int WiFiSearching : 1;
    double backgroundActivityDisplayStartDate;
    unsigned int shouldShowEmergencyOnlyStatus : 1;
    unsigned int secondaryCellularConfigured : 1;
    char primaryServiceBadgeString[100];
    char secondaryServiceBadgeString[100];
    char quietModeImage[256];
    char quietModeName[256];
    unsigned int extra1 : 1;
};

struct StatusBarOverrideData {
    bool overrideItemIsEnabled[46];
    unsigned int overrideTimeString : 1;
    unsigned int overrideDateString : 1;
    unsigned int overrideGSMSignalStrengthRaw : 1;
    unsigned int overrideSecondaryGSMSignalStrengthRaw : 1;
    unsigned int overrideGSMSignalStrengthBars : 1;
    unsigned int overrideSecondaryGSMSignalStrengthBars : 1;
    unsigned int overrideServiceString : 1;
    unsigned int overrideSecondaryServiceString : 1;
    unsigned int overrideServiceImages : 2;
    unsigned int overrideOperatorDirectory : 1;
    unsigned int overrideServiceContentType : 1;
    unsigned int overrideSecondaryServiceContentType : 1;
    unsigned int overrideWiFiSignalStrengthRaw : 1;
    unsigned int overrideWiFiSignalStrengthBars : 1;
    unsigned int overrideDataNetworkType : 1;
    unsigned int overrideSecondaryDataNetworkType : 1;
    unsigned int disallowsCellularDataNetworkTypes : 1;
    unsigned int overrideBatteryCapacity : 1;
    unsigned int overrideBatteryState : 1;
    unsigned int overrideBatteryDetailString : 1;
    unsigned int overrideBluetoothBatteryCapacity : 1;
    unsigned int overrideThermalColor : 1;
    unsigned int overrideSlowActivity : 1;
    unsigned int overrideActivityDisplayId : 1;
    unsigned int overrideBluetoothConnected : 1;
    unsigned int overrideBreadcrumb : 1;
    unsigned int overrideLock;
    unsigned int overrideDisplayRawGSMSignal : 1;
    unsigned int overrideDisplayRawWiFiSignal : 1;
    unsigned int overridePersonName : 1;
    unsigned int overrideWiFiLinkWarning : 1;
    unsigned int overrideSecondaryCellularConfigured : 1;
    unsigned int overridePrimaryServiceBadgeString : 1;
    unsigned int overrideSecondaryServiceBadgeString : 1;
    unsigned int overrideQuietModeImage : 1;
    unsigned int overrideQuietModeName : 1;
    unsigned int overrideExtra1 : 1;
    struct StatusBarRawData values;
};

NSData *VehicleStatusBarOverrideData(VehicleStatusBarConfig config) {
    struct StatusBarOverrideData data;
    memset(&data, 0, sizeof(data));

    if (config.overrideCarrier) {
        data.overrideServiceString = 1;
        strlcpy(data.values.serviceString, config.carrier, sizeof(data.values.serviceString));
        // SpringBoard crossfades from the old to the new operator name; without
        // this the status bar keeps showing the old/empty crossfade string.
        strlcpy(data.values.serviceCrossfadeString, config.carrier,
                sizeof(data.values.serviceCrossfadeString));
    }
    if (config.overrideSecondaryCarrier) {
        data.overrideSecondaryServiceString = 1;
        data.values.secondaryCellularConfigured = 1;
        data.overrideSecondaryCellularConfigured = 1;
        strlcpy(data.values.secondaryServiceString, config.secondaryCarrier,
                sizeof(data.values.secondaryServiceString));
        strlcpy(data.values.secondaryServiceCrossfadeString, config.secondaryCarrier,
                sizeof(data.values.secondaryServiceCrossfadeString));
    }
    if (config.overrideTime) {
        data.overrideTimeString = 1;
        strlcpy(data.values.timeString, config.timeText, sizeof(data.values.timeString));
    }
    if (config.overrideBattery) {
        data.overrideBatteryCapacity = 1;
        data.values.batteryCapacity = config.batteryCapacity;
    }
    if (config.overrideBatteryDetailString) {
        data.overrideBatteryDetailString = 1;
        strlcpy(data.values.batteryDetailString, config.batteryDetailString,
                sizeof(data.values.batteryDetailString));
    }
    if (config.overrideGSMBars) {
        data.overrideGSMSignalStrengthBars = 1;
        data.values.GSMSignalStrengthBars = config.gsmBars;
    }
    if (config.overrideSecondaryGSMBars) {
        data.overrideSecondaryGSMSignalStrengthBars = 1;
        data.values.secondaryCellularConfigured = 1;
        data.overrideSecondaryCellularConfigured = 1;
        data.values.secondaryGSMSignalStrengthBars = config.secondaryGsmBars;
    }
    if (config.overrideWiFiBars) {
        data.overrideWiFiSignalStrengthBars = 1;
        data.values.WiFiSignalStrengthBars = config.wifiBars;
    }
    if (config.overrideBreadcrumb) {
        data.overrideBreadcrumb = 1;
        strlcpy(data.values.breadcrumbTitle, config.breadcrumb, sizeof(data.values.breadcrumbTitle));
    }

    return [NSData dataWithBytes:&data length:sizeof(data)];
}

size_t VehicleStatusBarOverrideDataSize(void) {
    return sizeof(struct StatusBarOverrideData);
}

NSDictionary *VehicleStatusBarDescribe(NSData *data) {
    if (data.length != sizeof(struct StatusBarOverrideData)) {
        return @{ @"valid": @NO, @"size": @(data.length),
                  @"expected": @(sizeof(struct StatusBarOverrideData)) };
    }
    struct StatusBarOverrideData *d = (struct StatusBarOverrideData *)data.bytes;
    NSMutableArray *enabled = [NSMutableArray array];
    for (int i = 0; i < 46; i++) {
        if (d->overrideItemIsEnabled[i]) [enabled addObject:@(i)];
    }
    return @{
        @"valid": @YES,
        @"size": @(data.length),
        @"overrideBatteryCapacity": @(d->overrideBatteryCapacity),
        @"batteryCapacity": @(d->values.batteryCapacity),
        @"overrideServiceString": @(d->overrideServiceString),
        @"serviceString": @(d->values.serviceString),
        @"serviceCrossfadeString": @(d->values.serviceCrossfadeString),
        @"overrideTimeString": @(d->overrideTimeString),
        @"timeString": @(d->values.timeString),
        @"overriddenItems": enabled,
        @"batteryItemEnabled": @(d->values.itemIsEnabled[12]),
        @"batteryItemOverride": @(d->overrideItemIsEnabled[12]),
    };
}
