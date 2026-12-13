// SPDX-License-Identifier: GPL-3.0-only
//
//  StatusBarArchive.swift
//  iOS 27+ ``StatusBarOverrides.archive`` writer.
//
//  Starting with iOS 27 SpringBoard reads an NSKeyedArchiver binary plist from
//  /var/mobile/Library/SpringBoard/StatusBarOverrides.archive via
//  SBSystemStatusStatusBarOverridesArchiver, storing an
//  _SBSystemStatusStatusBarOverridesArchiveRecord whose statusBarData is a full
//  STStatusBarData (cellular, clock, battery, Wi-Fi, back navigation).
//
//  The archive must be a *binary* plist: the same graph as XML unarchives the
//  strings fine but SpringBoard normalises its numeric fields to 0.
//
//  Layout and defaults follow iOS 27 SystemStatus.framework & GoldensHQ/GoldenNugget.
//

import Foundation

nonisolated enum StatusBarArchive {
    static let path = "/private/var/mobile/Library/SpringBoard/StatusBarOverrides.archive"

    private static let cellularChain = [
        "STStatusBarDataCellularEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let wifiChain = [
        "STStatusBarDataWifiEntry",
        "STStatusBarDataNetworkEntry",
        "STStatusBarDataIntegerEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let batteryChain = [
        "STStatusBarDataBatteryEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let stringChain = [
        "STStatusBarDataStringEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let entryChain = [
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let boolEntryChain = [
        "STStatusBarDataBoolEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let locationChain = [
        "STStatusBarDataLocationEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static let quietModeChain = [
        "STStatusBarDataQuietModeEntry",
        "STStatusBarDataBoolImageEntry",
        "STStatusBarDataImageEntry",
        "STStatusBarDataEntry",
        "NSObject",
    ]

    private static func classDef(_ name: String, _ chain: [String]) -> BPValue {
        .dict([
            ("$classname", .string(name)),
            ("$classes", .array(chain.map { .string($0) })),
        ])
    }

    /// Builds the binary archive from a full `StatusBarConfig`.
    static func data(from config: StatusBarConfig) -> Data? {
        var objects: [BPValue] = [.string("$null")]
        func add(_ value: BPValue) -> Int {
            objects.append(value)
            return objects.count - 1
        }

        var dataPairs: [(String, BPValue)] = []
        var rootPairs: [(String, BPValue)] = []
        let rootIndex = add(.dict([]))
        let dataIndex = add(.dict([]))
        rootPairs.append(("statusBarData", .uid(dataIndex)))

        var classCache: [String: Int] = [:]
        func classUID(_ name: String, _ chain: [String]) -> BPValue {
            if let existing = classCache[name] { return .uid(existing) }
            let idx = add(classDef(name, chain))
            classCache[name] = idx
            return .uid(idx)
        }

        func addCellular(_ carrier: String?, bars: Int?, type: Int = 0) -> Int {
            let clamped = max(0, min(5, bars ?? 4))
            let clampedType = max(0, min(15, type))
            let textRef: BPValue
            if let carrier, !carrier.isEmpty {
                textRef = .uid(add(.string(String(carrier.prefix(64)))))
            } else {
                textRef = .uid(0)
            }
            let pairs: [(String, BPValue)] = [
                ("badgeString", .uid(0)),
                ("callForwardingEnabled", .bool(false)),
                ("crossfadeString", textRef),
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clamped)),
                ("enabled", .bool(true)),
                ("isBootstrapCellular", .bool(false)),
                ("lowDataModeActive", .bool(false)),
                ("numberSharingState", .int(0)),
                ("rawValue", .int(clamped)),
                ("showsSOSWhenDisabled", .bool(false)),
                ("sosAvailable", .bool(false)),
                ("status", .int(5)),
                ("string", textRef),
                ("suffixString", .uid(0)),
                ("type", .int(clampedType)),
                ("wifiCallingEnabled", .bool(false)),
                ("$class", classUID("STStatusBarDataCellularEntry", cellularChain)),
            ]
            return add(.dict(pairs))
        }

        func addStringEntry(_ text: String) -> Int {
            let textIndex = add(.string(String(text.prefix(64))))
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(true)),
                ("stringValue", .uid(textIndex)),
                ("$class", classUID("STStatusBarDataStringEntry", stringChain)),
            ]
            return add(.dict(pairs))
        }

        func addBattery(_ percent: Int) -> Int {
            let clamped = max(0, min(100, percent))
            let pairs: [(String, BPValue)] = [
                ("capacity", .int(clamped)),
                ("detailString", .uid(0)),
                ("enabled", .bool(true)),
                ("prominentlyShowsDetailString", .int(0)),
                ("saverModeActive", .int(0)),
                ("state", .int(0)),
                ("$class", classUID("STStatusBarDataBatteryEntry", batteryChain)),
            ]
            return add(.dict(pairs))
        }

        func addWifi(_ bars: Int) -> Int {
            let clamped = max(0, min(3, bars))
            let pairs: [(String, BPValue)] = [
                ("displayRawValue", .int(0)),
                ("displayValue", .int(clamped)),
                ("enabled", .bool(true)),
                ("lowDataModeActive", .bool(false)),
                ("rawValue", .int(clamped)),
                ("status", .int(5)),
                ("string", .uid(0)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataWifiEntry", wifiChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataEntry", entryChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledBoolEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("$class", classUID("STStatusBarDataBoolEntry", boolEntryChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledLocationEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("enabled", .bool(false)),
                ("type", .int(0)),
                ("$class", classUID("STStatusBarDataLocationEntry", locationChain)),
            ]
            return add(.dict(pairs))
        }

        func addDisabledQuietModeEntry() -> Int {
            let pairs: [(String, BPValue)] = [
                ("boolValue", .bool(false)),
                ("enabled", .bool(false)),
                ("focusName", .uid(0)),
                ("imageName", .uid(0)),
                ("$class", classUID("STStatusBarDataQuietModeEntry", quietModeChain)),
            ]
            return add(.dict(pairs))
        }

        let hasPrimaryCellular = (config.carrierOn && !config.carrier.isEmpty) || config.gsmOn
        if hasPrimaryCellular {
            let name = config.carrierOn ? config.carrier : nil
            let bars = config.gsmOn ? config.gsmBars : nil
            dataPairs.append(("cellularEntry", .uid(addCellular(name, bars: bars, type: config.cellularType))))
        }
        if (config.secondaryCarrierOn && !config.secondaryCarrier.isEmpty) || config.secondaryGsmOn {
            let name = config.secondaryCarrierOn ? config.secondaryCarrier : nil
            let bars = config.secondaryGsmOn ? config.secondaryGsmBars : nil
            let secondaryType = hasPrimaryCellular ? 0 : config.cellularType
            dataPairs.append(("secondaryCellularEntry", .uid(addCellular(name, bars: bars, type: secondaryType))))
        }
        if config.timeOn && !config.time.isEmpty {
            let entryIdx = addStringEntry(config.time)
            dataPairs.append(("timeEntry", .uid(entryIdx)))
            dataPairs.append(("shortTimeEntry", .uid(entryIdx)))
        }
        if config.batteryOn {
            dataPairs.append(("mainBatteryEntry", .uid(addBattery(config.battery))))
        }
        if config.wifiOn {
            dataPairs.append(("wifiEntry", .uid(addWifi(config.wifiBars))))
        }
        if config.breadcrumbOn && !config.breadcrumb.isEmpty {
            dataPairs.append(("backNavigationEntry", .uid(addStringEntry(config.breadcrumb))))
        }
        if config.hideVPN {
            dataPairs.append(("vpnEntry", .uid(addDisabledEntry())))
        }
        if config.hideLocation {
            dataPairs.append(("locationEntry", .uid(addDisabledLocationEntry())))
        }
        if config.hideRotationLock {
            dataPairs.append(("rotationLockEntry", .uid(addDisabledEntry())))
        }
        if config.hideAlarm {
            dataPairs.append(("alarmEntry", .uid(addDisabledEntry())))
        }
        if config.hideRingerSilence {
            dataPairs.append(("ringerSilenceEntry", .uid(addDisabledBoolEntry())))
        }
        if config.hideQuietMode {
            dataPairs.append(("quietModeEntry", .uid(addDisabledQuietModeEntry())))
        }

        dataPairs.append(("$class", classUID("STStatusBarData", ["STStatusBarData", "NSObject"])))
        objects[dataIndex] = .dict(dataPairs)

        let setClass = classUID("NSSet", ["NSSet", "NSObject"])
        rootPairs.append(("suppressedBackgroundActivityIdentifiers",
                          .uid(add(.dict([
                            ("$class", setClass),
                            ("NS.objects", .array([])),
                          ])))))
        rootPairs.append(("$class", classUID(
            "_SBSystemStatusStatusBarOverridesArchiveRecord",
            ["_SBSystemStatusStatusBarOverridesArchiveRecord", "NSObject"])))
        objects[rootIndex] = .dict(rootPairs)

        let archive = BPValue.dict([
            ("$archiver", .string("NSKeyedArchiver")),
            ("$version", .int(100000)),
            ("$top", .dict([("root", .uid(rootIndex))])),
            ("$objects", .array(objects)),
        ])
        let encoded = BinaryPlist.encode(archive)
        return encoded.isEmpty ? nil : encoded
    }

    /// Convenience builder for carrier-only overrides (used by selftests).
    static func data(primaryCarrier: String?, secondaryCarrier: String?,
                     primaryBars: Int?, secondaryBars: Int?) -> Data? {
        var cfg = StatusBarConfig()
        if let primaryCarrier, !primaryCarrier.isEmpty {
            cfg.carrierOn = true
            cfg.carrier = primaryCarrier
        }
        if let secondaryCarrier, !secondaryCarrier.isEmpty {
            cfg.secondaryCarrierOn = true
            cfg.secondaryCarrier = secondaryCarrier
        }
        if let primaryBars {
            cfg.gsmOn = true
            cfg.gsmBars = primaryBars
        }
        if let secondaryBars {
            cfg.secondaryGsmOn = true
            cfg.secondaryGsmBars = secondaryBars
        }
        return data(from: cfg)
    }

    /// Resolve binary UIDs through Foundation without loading SpringBoard classes.
    /// A valid non-cellular archive has two nil names. A decoding failure returns nil.
    static func carrierNames(from data: Data) -> (primary: String?, secondary: String?)? {
        guard let decoder = try? NSKeyedUnarchiver(forReadingFrom: data) else {
            return nil
        }
        decoder.requiresSecureCoding = true
        decoder.decodingFailurePolicy = .setErrorAndReturn
        decoder.setClass(Record.self, forClassName: "_SBSystemStatusStatusBarOverridesArchiveRecord")
        decoder.setClass(BarData.self, forClassName: "STStatusBarData")
        decoder.setClass(Cellular.self, forClassName: "STStatusBarDataCellularEntry")
        let record = decoder.decodeObject(of: Record.self, forKey: NSKeyedArchiveRootObjectKey)
        decoder.finishDecoding()
        guard decoder.error == nil, let bar = record?.bar else {
            return nil
        }
        return (bar.primary?.name, bar.secondary?.name)
    }

    /// Read-only projections keep unrelated entries out of carrier diagnostics.
    @objc(VehicleStatusBarRecord)
    nonisolated private final class Record: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }

        let bar: BarData?

        required init?(coder: NSCoder) {
            bar = coder.decodeObject(of: BarData.self, forKey: "statusBarData")
        }

        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(VehicleStatusBarData)
    nonisolated private final class BarData: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }

        let primary: Cellular?
        let secondary: Cellular?

        required init?(coder: NSCoder) {
            primary = coder.containsValue(forKey: "cellularEntry")
                ? coder.decodeObject(of: Cellular.self, forKey: "cellularEntry") : nil
            secondary = coder.containsValue(forKey: "secondaryCellularEntry")
                ? coder.decodeObject(of: Cellular.self, forKey: "secondaryCellularEntry") : nil
        }

        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }

    @objc(VehicleStatusBarCellular)
    nonisolated private final class Cellular: NSObject, NSSecureCoding {
        static var supportsSecureCoding: Bool { true }

        let name: String?

        required init?(coder: NSCoder) {
            name = coder.decodeObject(of: NSString.self, forKey: "string") as String?
        }

        func encode(with coder: NSCoder) {
            coder.failWithError(CocoaError(.featureUnsupported))
        }
    }
}
