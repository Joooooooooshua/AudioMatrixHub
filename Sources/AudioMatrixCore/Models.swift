import Foundation
import CoreAudio
import CAudioMatrixRust

public enum AudioBusType: String, Codable, CaseIterable {
    case output = "output"
    case input = "input"

    public var displayName: String {
        switch self {
        case .output: return "Output Plugin Chain"
        case .input:  return "Mic Input Plugin Chain"
        }
    }

    public var graphIndex: Int {
        switch self {
        case .output: return 0
        case .input:  return 1
        }
    }

    public var graphName: String {
        switch self {
        case .output: return "Output_Bus_Master"
        case .input:  return "Input_Bus_Mic"
        }
    }
}

public enum SpeakerSimMode: String, Codable, CaseIterable, Identifiable {
    case off = "off"
    case nearfield = "nearfield"
    case studio = "studio"
    case stage = "stage"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off:       return "Off"
        case .nearfield: return "Nearfield"
        case .studio:    return "Studio"
        case .stage:     return "Stage"
        }
    }

    public var subtitle: String {
        switch self {
        case .off:       return "Standard stereo headphone isolation"
        case .nearfield: return "Tight desktop studio monitors (ITD/ILD crossfeed)"
        case .studio:    return "Acoustic control room monitors with natural early reflections"
        case .stage:     return "Wide concert stage ambience for classical & live music"
        }
    }

    public var defaultCrossfeed: Float {
        switch self {
        case .off:       return 0.0
        case .nearfield: return 0.55
        case .studio:    return 0.60
        case .stage:     return 0.38
        }
    }

    public var defaultRoomAmbience: Float {
        switch self {
        case .off:       return 0.0
        case .nearfield: return 0.22
        case .studio:    return 0.45
        case .stage:     return 0.68
        }
    }
}

public enum EQToneProfile: String, Codable, CaseIterable, Identifiable {
    case off = "off"
    case warm = "warm"
    case clear = "clear"
    case bassBoost = "bassBoost"
    case vShape = "vShape"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .off:       return "Off"
        case .warm:      return "Warm"
        case .clear:     return "Clear"
        case .bassBoost: return "Bass+"
        case .vShape:    return "V-Shape"
        }
    }

    public var subtitle: String {
        switch self {
        case .off:       return "Uncolored 0 dB frequency response"
        case .warm:      return "Full-bodied low-mids with smoothed upper treble"
        case .clear:     return "Enhanced vocal presence and high-frequency air"
        case .bassBoost: return "Deep low-end sub & punch boost"
        case .vShape:    return "Boosted lows and highs with recessed mids for dance & pop"
        }
    }

    public var defaultBassDB: Float {
        switch self {
        case .off:       return 0.0
        case .warm:      return 2.5
        case .clear:     return -1.0
        case .bassBoost: return 4.2
        case .vShape:    return 3.5
        }
    }

    public var defaultMidDB: Float {
        switch self {
        case .off:       return 0.0
        case .warm:      return -0.5
        case .clear:     return 2.0
        case .bassBoost: return 0.0
        case .vShape:    return -1.5
        }
    }

    public var defaultTrebleDB: Float {
        switch self {
        case .off:       return 0.0
        case .warm:      return -1.5
        case .clear:     return 2.5
        case .bassBoost: return 0.5
        case .vShape:    return 3.2
        }
    }
}

public struct BuiltInDSPSettings: Codable, Equatable {
    public var speakerMode: SpeakerSimMode
    public var eqProfile: EQToneProfile
    public var crossfeedAmount: Float
    public var roomAmbience: Float
    public var bassTiltDB: Float
    public var midTiltDB: Float
    public var trebleTiltDB: Float
    public var safeHeadroomLimiter: Bool

    public init(
        speakerMode: SpeakerSimMode = .off,
        eqProfile: EQToneProfile = .off,
        crossfeedAmount: Float? = nil,
        roomAmbience: Float? = nil,
        bassTiltDB: Float? = nil,
        midTiltDB: Float? = nil,
        trebleTiltDB: Float? = nil,
        safeHeadroomLimiter: Bool = true
    ) {
        self.speakerMode = speakerMode
        self.eqProfile = eqProfile
        self.crossfeedAmount = crossfeedAmount ?? speakerMode.defaultCrossfeed
        self.roomAmbience = roomAmbience ?? speakerMode.defaultRoomAmbience
        self.bassTiltDB = bassTiltDB ?? eqProfile.defaultBassDB
        self.midTiltDB = midTiltDB ?? eqProfile.defaultMidDB
        self.trebleTiltDB = trebleTiltDB ?? eqProfile.defaultTrebleDB
        self.safeHeadroomLimiter = safeHeadroomLimiter
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let spk = try c.decodeIfPresent(SpeakerSimMode.self, forKey: .speakerMode) ?? .off
        let eq = try c.decodeIfPresent(EQToneProfile.self, forKey: .eqProfile) ?? .off
        self.speakerMode = spk
        self.eqProfile = eq
        self.crossfeedAmount = try c.decodeIfPresent(Float.self, forKey: .crossfeedAmount) ?? spk.defaultCrossfeed
        self.roomAmbience = try c.decodeIfPresent(Float.self, forKey: .roomAmbience) ?? spk.defaultRoomAmbience
        self.bassTiltDB = try c.decodeIfPresent(Float.self, forKey: .bassTiltDB) ?? eq.defaultBassDB
        self.midTiltDB = try c.decodeIfPresent(Float.self, forKey: .midTiltDB) ?? eq.defaultMidDB
        self.trebleTiltDB = try c.decodeIfPresent(Float.self, forKey: .trebleTiltDB) ?? eq.defaultTrebleDB
        self.safeHeadroomLimiter = try c.decodeIfPresent(Bool.self, forKey: .safeHeadroomLimiter) ?? true
    }

    public mutating func applySpeakerMode(_ mode: SpeakerSimMode) {
        speakerMode = mode
        crossfeedAmount = mode.defaultCrossfeed
        roomAmbience = mode.defaultRoomAmbience
    }

    public mutating func applyEQProfile(_ profile: EQToneProfile) {
        eqProfile = profile
        bassTiltDB = profile.defaultBassDB
        midTiltDB = profile.defaultMidDB
        trebleTiltDB = profile.defaultTrebleDB
    }

    public var summaryTitle: String {
        switch (speakerMode != .off, eqProfile != .off) {
        case (true, true):   return "\(speakerMode.title) + \(eqProfile.title)"
        case (true, false):  return speakerMode.title
        case (false, true):  return eqProfile.title
        case (false, false): return isEnabled ? "Custom" : "Direct"
        }
    }

    public var isEnabled: Bool {
        speakerMode != .off ||
        eqProfile != .off ||
        crossfeedAmount > 0.01 ||
        roomAmbience > 0.01 ||
        abs(bassTiltDB) > 0.05 ||
        abs(midTiltDB) > 0.05 ||
        abs(trebleTiltDB) > 0.05
    }
}

public struct AudioDeviceInfo: Identifiable, Equatable, Codable {
    public let id: UInt32
    public let uid: String
    public let name: String
    public let hasInput: Bool
    public let hasOutput: Bool
    public let sampleRate: Double
    public let transportType: String
    public var volume: Float
    public var hasHardwareVolume: Bool
    public var usbVendorID: UInt16?
    public var usbProductID: UInt16?
    public var modelUID: String?
    public var isBuiltIn: Bool

    public init(
        id: UInt32,
        uid: String,
        name: String,
        hasInput: Bool,
        hasOutput: Bool,
        sampleRate: Double,
        transportType: String,
        volume: Float = 1.0,
        hasHardwareVolume: Bool = true,
        usbVendorID: UInt16? = nil,
        usbProductID: UInt16? = nil,
        modelUID: String? = nil,
        isBuiltIn: Bool? = nil
    ) {
        self.id = id
        self.uid = uid
        self.name = name
        self.hasInput = hasInput
        self.hasOutput = hasOutput
        self.sampleRate = sampleRate
        self.transportType = transportType
        self.volume = volume
        self.hasHardwareVolume = hasHardwareVolume
        self.usbVendorID = usbVendorID
        self.usbProductID = usbProductID
        self.modelUID = modelUID
        self.isBuiltIn = isBuiltIn ?? (transportType == "Built-in")
    }

    public var usbVidPidString: String? {
        guard let v = usbVendorID, let p = usbProductID else { return nil }
        return String(format: "0x%04x:0x%04x", v, p)
    }

    public var isVirtual: Bool {
        transportType == "Virtual" ||
        name.contains("BlackHole") ||
        name.contains("MOTIV Mix") ||
        uid == "com.audiomatrix.virtual.mic" ||
        name.contains("AudioMatrix Virtual Mic")
    }

    public var isBluetooth: Bool {
        transportType == "Bluetooth" || name.localizedCaseInsensitiveContains("AirPods") || name.localizedCaseInsensitiveContains("Beats")
    }

    public var sfSymbolName: String {
        symbolName(forOutput: false)
    }

    public var outputSFSymbolName: String {
        symbolName(forOutput: true)
    }

    private func symbolName(forOutput: Bool) -> String {
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpods") { return "airpodspro" }
        if forOutput {
            if lower.contains("mv7") || lower.contains("shure") || lower.contains("fosi") || lower.contains("dac") || lower.contains("sk02") {
                return "headphones"
            }
        } else {
            if lower.contains("mv7") || lower.contains("shure") || (hasInput && !hasOutput) { return "mic.fill" }
            if lower.contains("fosi") || lower.contains("dac") || lower.contains("sk02") { return "headphones" }
        }
        if lower.contains("macbook") && hasOutput { return "laptopcomputer" }
        if lower.contains("lg") || lower.contains("hdr") || transportType == "DisplayPort" { return "display" }
        if transportType == "Aggregate" || transportType == "Shared" { return "person.2.wave.2.fill" }
        if isVirtual { return "point.3.connected.trianglepath.dotted" }
        return forOutput || hasOutput ? "hifispeaker.fill" : "mic.fill"
    }
}

public struct PluginSlot: Identifiable, Equatable, Codable {
    public var id: Int { nodeId }
    public var nodeId: Int
    public var slug: String
    public var name: String
    public var format: String
    public var identifier: String
    public var bus: AudioBusType
    public var bypass: Bool
    public var gain: Float

    public init(nodeId: Int, slug: String? = nil, name: String, format: String, identifier: String, bus: AudioBusType = .output, bypass: Bool = false, gain: Float = 1.0) {
        self.nodeId = nodeId
        self.slug = slug ?? Self.slugify(name)
        self.name = name
        self.format = format
        self.identifier = identifier
        self.bus = bus
        self.bypass = bypass
        self.gain = gain
    }

    /// Matches Kushview Element's `detail::oscSlugify` rule via Rust C-ABI (`am_osc_slugify`).
    public static func slugify(_ input: String) -> String {
        let cap = max(64, input.utf8.count + 16)
        var outBuf = [CChar](repeating: 0, count: cap)
        let written = input.withCString { cStr in
            outBuf.withUnsafeMutableBufferPointer { ptr in
                am_osc_slugify(cStr, ptr.baseAddress, ptr.count)
            }
        }
        if written == 0 {
            return "node"
        }
        return String(cString: outBuf)
    }
}

public struct InstalledPlugin: Identifiable, Equatable, Codable {
    public var id: String { identifier }
    public let name: String
    public let format: String
    public let identifier: String

    public init(name: String, format: String, identifier: String) {
        self.name = name
        self.format = format
        self.identifier = identifier
    }
}

public struct AppRouteRule: Codable, Equatable, Identifiable {
    public var id: String { bundleId }
    public var bundleId: String
    public var targetDevice: String
    public var volume: Int

    public init(bundleId: String, targetDevice: String, volume: Int = 100) {
        self.bundleId = bundleId
        self.targetDevice = targetDevice
        self.volume = volume
    }
}

public struct AppRoutingPreset: Codable, Equatable, Identifiable {
    public var id: String { name }
    public var name: String
    public var apps: [AppRouteRule]

    public init(name: String, apps: [AppRouteRule]) {
        self.name = name
        self.apps = apps
    }
}

public struct AppMixerState: Codable, Equatable, Identifiable {
    public var id: String { bundleId }
    public var bundleId: String
    public var volume: Float // 0.0 ... 2.0 (1.0 = 100%)
    public var isMuted: Bool
    public var targetDeviceUID: String?

    public init(
        bundleId: String,
        volume: Float = 1.0,
        isMuted: Bool = false,
        targetDeviceUID: String? = nil
    ) {
        self.bundleId = bundleId
        self.volume = max(0.0, min(2.0, volume))
        self.isMuted = isMuted
        self.targetDeviceUID = targetDeviceUID
    }

    public var isDefault: Bool {
        abs(volume - 1.0) < 0.01 && !isMuted && targetDeviceUID == nil
    }
}

public struct LoopbackAppState: Codable, Equatable, Identifiable {
    public var id: String { bundleId }
    public var bundleId: String
    public var isIncluded: Bool
    public var volume: Float // 0.0 ... 2.0 (1.0 = 100%)

    public init(bundleId: String, isIncluded: Bool = true, volume: Float = 1.0) {
        self.bundleId = bundleId
        self.isIncluded = isIncluded
        self.volume = max(0.0, min(2.0, volume))
    }

    public var isDefault: Bool {
        isIncluded && abs(volume - 1.0) < 0.01
    }
}

public struct LoopbackConfig: Codable, Equatable {
    public var virtualBusName: String
    public var includeMicrophone: Bool
    public var micGain: Float
    public var loopbackGain: Float

    public init(
        virtualBusName: String = "AudioMatrix Virtual Mic",
        includeMicrophone: Bool = false,
        micGain: Float = 1.8,
        loopbackGain: Float = 1.0
    ) {
        self.virtualBusName = virtualBusName
        self.includeMicrophone = includeMicrophone
        self.micGain = micGain
        self.loopbackGain = loopbackGain
    }
}

public enum SensitivityUnit: String, Codable, CaseIterable, Identifiable {
    case dbPerVrms = "dB/Vrms"
    case dbPerMw = "dB/mW"

    public var id: String { rawValue }
}

public struct ImpedanceVoltageTier: Codable, Equatable {
    public var minOhms: Double
    public var maxOhms: Double
    public var vMax: Double

    public init(minOhms: Double, maxOhms: Double, vMax: Double) {
        self.minOhms = minOhms
        self.maxOhms = maxOhms
        self.vMax = max(0.05, vMax)
    }
}

public struct DACMatchRule: Codable, Equatable {
    public var isBuiltIn: Bool?
    public var macBookProHighZ: Bool?
    public var usbIds: [String]
    public var usbVid: String?
    public var usbPid: String?
    public var nameRegex: String?

    public init(
        isBuiltIn: Bool? = nil,
        macBookProHighZ: Bool? = nil,
        usbIds: [String] = [],
        usbVid: String? = nil,
        usbPid: String? = nil,
        nameRegex: String? = nil
    ) {
        self.isBuiltIn = isBuiltIn
        self.macBookProHighZ = macBookProHighZ
        self.usbIds = usbIds
        self.usbVid = usbVid
        self.usbPid = usbPid
        self.nameRegex = nameRegex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn)
        self.macBookProHighZ = try c.decodeIfPresent(Bool.self, forKey: .macBookProHighZ)
        self.usbIds = try c.decodeIfPresent([String].self, forKey: .usbIds) ?? []
        self.usbVid = try c.decodeIfPresent(String.self, forKey: .usbVid)
        self.usbPid = try c.decodeIfPresent(String.self, forKey: .usbPid)
        self.nameRegex = try c.decodeIfPresent(String.self, forKey: .nameRegex)
    }
}

public struct DACProfile: Codable, Equatable, Identifiable {
    public var id: String
    public var brand: String
    public var name: String
    public var aliases: [String]
    public var match: DACMatchRule?
    public var hasPhysicalKnob: Bool
    public var knobInstruction: String?
    public var vMax: Double
    public var zOut: Double
    public var impedanceVoltageTiers: [ImpedanceVoltageTier]?

    public init(
        id: String = UUID().uuidString,
        brand: String = "",
        name: String,
        aliases: [String] = [],
        match: DACMatchRule? = nil,
        hasPhysicalKnob: Bool = false,
        knobInstruction: String? = nil,
        vMax: Double,
        zOut: Double = 0.0,
        impedanceVoltageTiers: [ImpedanceVoltageTier]? = nil
    ) {
        self.id = id
        self.brand = brand
        self.name = name
        self.aliases = aliases
        self.match = match
        self.hasPhysicalKnob = hasPhysicalKnob
        self.knobInstruction = knobInstruction
        self.vMax = max(0.05, vMax)
        self.zOut = max(0.0, zOut)
        self.impedanceVoltageTiers = impedanceVoltageTiers
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.brand = try c.decodeIfPresent(String.self, forKey: .brand) ?? ""
        self.name = try c.decode(String.self, forKey: .name)
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.match = try c.decodeIfPresent(DACMatchRule.self, forKey: .match)
        self.hasPhysicalKnob = try c.decodeIfPresent(Bool.self, forKey: .hasPhysicalKnob) ?? false
        self.knobInstruction = try c.decodeIfPresent(String.self, forKey: .knobInstruction)
        self.vMax = max(0.05, try c.decode(Double.self, forKey: .vMax))
        self.zOut = max(0.0, try c.decodeIfPresent(Double.self, forKey: .zOut) ?? 0.0)
        self.impedanceVoltageTiers = try c.decodeIfPresent([ImpedanceVoltageTier].self, forKey: .impedanceVoltageTiers)
    }

    public func matchesID(_ queryID: String) -> Bool {
        id == queryID || aliases.contains(queryID)
    }

    public func effectiveVMax(forImpedance zHp: Double) -> Double {
        if let tiers = impedanceVoltageTiers {
            for t in tiers where zHp >= t.minOhms && zHp <= t.maxOhms {
                return max(0.05, t.vMax)
            }
        }
        return vMax
    }

    public static func fromPower(id: String = UUID().uuidString, name: String, watts: Double, loadOhms: Double, zOut: Double = 0.0) -> DACProfile {
        let v = am_spl_vmax_from_power(watts, loadOhms)
        return DACProfile(id: id, name: name, vMax: max(0.05, v), zOut: zOut)
    }
}

public struct HeadphoneProfile: Codable, Equatable, Identifiable {
    public var id: String
    public var brand: String
    public var name: String
    public var aliases: [String]
    public var type: String
    public var impedance: Double
    public var sensitivityUnit: SensitivityUnit
    public var sensitivityValue: Double
    public var calOffset: Double
    public var source: String?

    public var displayName: String {
        if brand.isEmpty || name.localizedCaseInsensitiveContains(brand) {
            return name
        }
        return "\(brand) \(name)"
    }

    public init(
        id: String = UUID().uuidString,
        brand: String = "",
        name: String,
        aliases: [String] = [],
        type: String = "open-back",
        impedance: Double,
        sensitivityUnit: SensitivityUnit,
        sensitivityValue: Double,
        calOffset: Double = 0.0,
        source: String? = nil
    ) {
        self.id = id
        self.brand = brand
        self.name = name
        self.aliases = aliases
        self.type = type
        self.impedance = max(1.0, impedance)
        self.sensitivityUnit = sensitivityUnit
        self.sensitivityValue = sensitivityValue
        self.calOffset = max(-6.0, min(6.0, calOffset))
        self.source = source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.brand = try c.decodeIfPresent(String.self, forKey: .brand) ?? ""
        self.name = try c.decode(String.self, forKey: .name)
        self.aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        self.type = try c.decodeIfPresent(String.self, forKey: .type) ?? "open-back"
        self.impedance = max(1.0, try c.decode(Double.self, forKey: .impedance))
        self.sensitivityUnit = try c.decode(SensitivityUnit.self, forKey: .sensitivityUnit)
        self.sensitivityValue = try c.decode(Double.self, forKey: .sensitivityValue)
        self.calOffset = max(-6.0, min(6.0, try c.decodeIfPresent(Double.self, forKey: .calOffset) ?? 0.0))
        self.source = try c.decodeIfPresent(String.self, forKey: .source)
    }

    public func matchesID(_ queryID: String) -> Bool {
        id == queryID || aliases.contains(queryID)
    }

    public func splMax(on dac: DACProfile, chainOffset: Double = 0.0) -> Double {
        let effVMax = dac.effectiveVMax(forImpedance: impedance)
        return am_spl_compute_max(
            effVMax,
            dac.zOut,
            impedance,
            sensitivityValue,
            sensitivityUnit == .dbPerMw,
            calOffset + chainOffset
        )
    }
}

public enum CalibrationMode: String, Codable, Equatable {
    case exact
    case estimated

    public var badgeLabel: String {
        switch self {
        case .exact: return "Exact"
        case .estimated: return "Est."
        }
    }
}

public struct CalibrationEntry: Codable, Equatable {
    public var dacId: String
    public var headphoneId: String
    public var offsetDB: Double
    public var mode: CalibrationMode

    public init(dacId: String, headphoneId: String, offsetDB: Double, mode: CalibrationMode) {
        self.dacId = dacId
        self.headphoneId = headphoneId
        self.offsetDB = offsetDB
        self.mode = mode
    }
}

private struct DACsDBDoc: Codable {
    var schemaVersion: Int
    var dacs: [DACProfile]
}

private struct HeadphonesDBDoc: Codable {
    var schemaVersion: Int
    var headphones: [HeadphoneProfile]
}

public struct GearUserOverlay: Codable, Equatable {
    public var customDACs: [DACProfile]
    public var customHeadphones: [HeadphoneProfile]
    public var headphoneCalOffsets: [String: Double]
    public var calibrations: [CalibrationEntry]
    public var deviceDACBindings: [String: String]
    public var pinnedHeadphoneIDs: [String]
    public var dismissedKnobTips: [String]

    public static let defaultPinnedIDs: [String] = [
        "sennheiser_hd550",
        "hifiman_he400se",
        "ath_m50x",
        "moondrop_aria2"
    ]

    public init(
        customDACs: [DACProfile] = [],
        customHeadphones: [HeadphoneProfile] = [],
        headphoneCalOffsets: [String: Double] = [:],
        calibrations: [CalibrationEntry] = [],
        deviceDACBindings: [String: String] = [:],
        pinnedHeadphoneIDs: [String] = GearUserOverlay.defaultPinnedIDs,
        dismissedKnobTips: [String] = []
    ) {
        self.customDACs = customDACs
        self.customHeadphones = customHeadphones
        self.headphoneCalOffsets = headphoneCalOffsets
        self.calibrations = calibrations
        self.deviceDACBindings = deviceDACBindings
        self.pinnedHeadphoneIDs = pinnedHeadphoneIDs
        self.dismissedKnobTips = dismissedKnobTips
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.customDACs = try c.decodeIfPresent([DACProfile].self, forKey: .customDACs) ?? []
        self.customHeadphones = try c.decodeIfPresent([HeadphoneProfile].self, forKey: .customHeadphones) ?? []
        self.headphoneCalOffsets = try c.decodeIfPresent([String: Double].self, forKey: .headphoneCalOffsets) ?? [:]
        self.calibrations = try c.decodeIfPresent([CalibrationEntry].self, forKey: .calibrations) ?? []
        self.deviceDACBindings = try c.decodeIfPresent([String: String].self, forKey: .deviceDACBindings) ?? [:]
        self.pinnedHeadphoneIDs = try c.decodeIfPresent([String].self, forKey: .pinnedHeadphoneIDs) ?? Self.defaultPinnedIDs
        self.dismissedKnobTips = try c.decodeIfPresent([String].self, forKey: .dismissedKnobTips) ?? []
    }

    public func save(to path: String = AudioMatrixPaths.defaultGearProfilesPath) throws {
        let resolved = AudioMatrixPaths.expandTilde(path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let url = URL(fileURLWithPath: resolved)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}

public struct GearProfileLibrary: Codable, Equatable {
    public var dacs: [DACProfile]
    public var headphones: [HeadphoneProfile]

    public init(dacs: [DACProfile] = GearProfileLibrary.defaultDACs, headphones: [HeadphoneProfile] = GearProfileLibrary.defaultHeadphones) {
        self.dacs = dacs.isEmpty ? Self.defaultDACs : dacs
        self.headphones = headphones.isEmpty ? Self.defaultHeadphones : headphones
    }

    public static let defaultDACs: [DACProfile] = loadEmbedded().dacs
    public static let defaultHeadphones: [HeadphoneProfile] = loadEmbedded().headphones

    public static func loadEmbedded() -> GearProfileLibrary {
        let decoder = JSONDecoder()
        let dacJSON = String(cString: am_gear_embedded_dacs_json())
        let hpJSON = String(cString: am_gear_embedded_headphones_json())
        let dacs = (try? decoder.decode(DACsDBDoc.self, from: Data(dacJSON.utf8)))?.dacs ?? [
            DACProfile(id: "fosi_sk02_35_low", brand: "Fosi Audio", name: "Fosi SK02 (3.5mm Low Gain Max)", aliases: ["sk02_35_low"], vMax: 1.80, zOut: 0.5)
        ]
        let hps = (try? decoder.decode(HeadphonesDBDoc.self, from: Data(hpJSON.utf8)))?.headphones ?? [
            HeadphoneProfile(id: "sennheiser_hd550", brand: "Sennheiser", name: "HD 550", aliases: ["hd550"], impedance: 150.0, sensitivityUnit: .dbPerVrms, sensitivityValue: 106.7)
        ]
        return GearProfileLibrary(dacs: dacs, headphones: hps)
    }

    public static func load(from path: String = AudioMatrixPaths.defaultGearProfilesPath) -> GearProfileLibrary {
        loadMerged(overlayPath: path).library
    }

    public static func loadMerged(overlayPath: String = AudioMatrixPaths.defaultGearProfilesPath) -> (library: GearProfileLibrary, overlay: GearUserOverlay) {
        let decoder = JSONDecoder()
        let embedded = loadEmbedded()
        var baseDACs = embedded.dacs
        var baseHPs = embedded.headphones

        // Optional cached DB layer (updated only when user clicks "Update DB")
        let cacheDir = AudioMatrixPaths.defaultGearDBCacheDirectory
        if let dData = try? Data(contentsOf: URL(fileURLWithPath: "\(cacheDir)/dacs_db.json")),
           let cachedD = try? decoder.decode(DACsDBDoc.self, from: dData),
           cachedD.schemaVersion == 1, !cachedD.dacs.isEmpty {
            baseDACs = cachedD.dacs
        }
        if let hData = try? Data(contentsOf: URL(fileURLWithPath: "\(cacheDir)/headphones_db.json")),
           let cachedH = try? decoder.decode(HeadphonesDBDoc.self, from: hData),
           cachedH.schemaVersion == 1, !cachedH.headphones.isEmpty {
            baseHPs = cachedH
                .headphones
        }

        var overlay = GearUserOverlay()
        let resolvedOverlay = AudioMatrixPaths.expandTilde(overlayPath)
        if let data = try? Data(contentsOf: URL(fileURLWithPath: resolvedOverlay)) {
            if let decodedOverlay = try? decoder.decode(GearUserOverlay.self, from: data) {
                overlay = decodedOverlay
            } else if let legacy = try? decoder.decode(GearProfileLibrary.self, from: data) {
                // Transparent v2.1.x migration: preserve any custom DACs/HPs and manual calOffsets
                let customD = legacy.dacs.filter { ld in !baseDACs.contains(where: { $0.matchesID(ld.id) }) }
                let customH = legacy.headphones.filter { lh in !baseHPs.contains(where: { $0.matchesID(lh.id) }) }
                var offsets: [String: Double] = [:]
                for lh in legacy.headphones where abs(lh.calOffset) > 0.01 {
                    let targetID = baseHPs.first(where: { $0.matchesID(lh.id) })?.id ?? lh.id
                    offsets[targetID] = lh.calOffset
                }
                overlay = GearUserOverlay(customDACs: customD, customHeadphones: customH, headphoneCalOffsets: offsets)
                try? overlay.save(to: resolvedOverlay)
            }
        }

        // Merge overlay custom gear + manual calOffsets onto base catalog
        for cd in overlay.customDACs where !baseDACs.contains(where: { $0.matchesID(cd.id) }) {
            baseDACs.append(cd)
        }
        for ch in overlay.customHeadphones where !baseHPs.contains(where: { $0.matchesID(ch.id) }) {
            baseHPs.append(ch)
        }
        for idx in baseHPs.indices {
            if let off = overlay.headphoneCalOffsets[baseHPs[idx].id] {
                baseHPs[idx].calOffset = max(-6.0, min(6.0, off))
            }
        }
        return (GearProfileLibrary(dacs: baseDACs, headphones: baseHPs), overlay)
    }

    public func filterHeadphones(query: String, pinnedIDs: [String]) -> [HeadphoneProfile] {
        let pinnedSet = Set(pinnedIDs)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matches: [HeadphoneProfile]
        if trimmed.isEmpty {
            matches = headphones
        } else {
            let tokens = trimmed.split(separator: " ").map(String.init)
            let qCompact = String(trimmed.filter { $0.isLetter || $0.isNumber })
            matches = headphones.filter { hp in
                let full = hp.displayName.lowercased()
                let compact = String(full.filter { $0.isLetter || $0.isNumber })
                return tokens.allSatisfy { full.contains($0) || compact.contains($0) }
                    || (!qCompact.isEmpty && compact.contains(qCompact))
            }
        }
        return matches.sorted { a, b in
            let ap = pinnedSet.contains(a.id)
            let bp = pinnedSet.contains(b.id)
            if ap != bp { return ap && !bp }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }
    }

    public func save(to path: String = AudioMatrixPaths.defaultGearProfilesPath) throws {
        let (_, existingOverlay) = Self.loadMerged(overlayPath: path)
        try existingOverlay.save(to: path)
    }
}

public struct SPLReferenceConfig: Codable, Equatable {
    public var enabled: Bool
    public var selectedDACId: String
    public var selectedHeadphoneId: String
    public var masterGainDB: Float
    public var loudnessEnabled: Bool
    public var loudnessStrength: Float
    public var refSPLdB: Double
    public var mixingBypass: Bool
    public var ceilingDB: Double
    public var casualAGCEnabled: Bool
    public var showUnweightedSPL: Bool
    public var volumeKeyInterceptEnabled: Bool
    public var volumeKeyStepDB: Float
    public var autoDetectDACEnabled: Bool

    public init(
        enabled: Bool = false,
        selectedDACId: String = "fosi_sk02_35_low",
        selectedHeadphoneId: String = "sennheiser_hd550",
        masterGainDB: Float = -18.0,
        loudnessEnabled: Bool = true,
        loudnessStrength: Float = 0.65,
        refSPLdB: Double = 80.0,
        mixingBypass: Bool = false,
        ceilingDB: Double = 90.0,
        casualAGCEnabled: Bool = false,
        showUnweightedSPL: Bool = false,
        volumeKeyInterceptEnabled: Bool = false,
        volumeKeyStepDB: Float = 0.5,
        autoDetectDACEnabled: Bool = true
    ) {
        self.enabled = enabled
        self.selectedDACId = selectedDACId
        self.selectedHeadphoneId = selectedHeadphoneId
        self.masterGainDB = masterGainDB
        self.loudnessEnabled = loudnessEnabled
        self.loudnessStrength = loudnessStrength
        self.refSPLdB = refSPLdB
        self.mixingBypass = mixingBypass
        self.ceilingDB = ceilingDB
        self.casualAGCEnabled = casualAGCEnabled
        self.showUnweightedSPL = showUnweightedSPL
        self.volumeKeyInterceptEnabled = volumeKeyInterceptEnabled
        self.volumeKeyStepDB = volumeKeyStepDB
        self.autoDetectDACEnabled = autoDetectDACEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        self.selectedDACId = try c.decodeIfPresent(String.self, forKey: .selectedDACId) ?? "fosi_sk02_35_low"
        self.selectedHeadphoneId = try c.decodeIfPresent(String.self, forKey: .selectedHeadphoneId) ?? "sennheiser_hd550"
        self.masterGainDB = try c.decodeIfPresent(Float.self, forKey: .masterGainDB) ?? -18.0
        self.loudnessEnabled = try c.decodeIfPresent(Bool.self, forKey: .loudnessEnabled) ?? true
        self.loudnessStrength = try c.decodeIfPresent(Float.self, forKey: .loudnessStrength) ?? 0.65
        self.refSPLdB = try c.decodeIfPresent(Double.self, forKey: .refSPLdB) ?? 80.0
        self.mixingBypass = try c.decodeIfPresent(Bool.self, forKey: .mixingBypass) ?? false
        self.ceilingDB = try c.decodeIfPresent(Double.self, forKey: .ceilingDB) ?? 90.0
        self.casualAGCEnabled = try c.decodeIfPresent(Bool.self, forKey: .casualAGCEnabled) ?? false
        self.showUnweightedSPL = try c.decodeIfPresent(Bool.self, forKey: .showUnweightedSPL) ?? false
        self.volumeKeyInterceptEnabled = try c.decodeIfPresent(Bool.self, forKey: .volumeKeyInterceptEnabled) ?? false
        self.volumeKeyStepDB = try c.decodeIfPresent(Float.self, forKey: .volumeKeyStepDB) ?? 0.5
        self.autoDetectDACEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDetectDACEnabled) ?? true
    }
}

public struct SPLTelemetrySnapshot: Equatable {
    public var shortTermDBA: Float = 0.0
    public var shortTermUnweighted: Float = 0.0
    public var fastPeakDBA: Float = 0.0
    public var fastPeakUnweighted: Float = 0.0
    public var limiterGRdB: Float = 0.0
    public var dosePercent: Double = 0.0
    public var splMaxDB: Float = 111.78
    public var targetSPLDB: Float = 79.78
    public var loudnessBassDB: Float = 0.0
    public var pinkNoiseAdBFS: Float = -16.2

    public init(
        shortTermDBA: Float = 0.0,
        shortTermUnweighted: Float = 0.0,
        fastPeakDBA: Float = 0.0,
        fastPeakUnweighted: Float = 0.0,
        limiterGRdB: Float = 0.0,
        dosePercent: Double = 0.0,
        splMaxDB: Float = 111.78,
        targetSPLDB: Float = 79.78,
        loudnessBassDB: Float = 0.0,
        pinkNoiseAdBFS: Float = -16.2
    ) {
        self.shortTermDBA = shortTermDBA
        self.shortTermUnweighted = shortTermUnweighted
        self.fastPeakDBA = fastPeakDBA
        self.fastPeakUnweighted = fastPeakUnweighted
        self.limiterGRdB = limiterGRdB
        self.dosePercent = dosePercent
        self.splMaxDB = splMaxDB
        self.targetSPLDB = targetSPLDB
        self.loudnessBassDB = loudnessBassDB
        self.pinkNoiseAdBFS = pinkNoiseAdBFS
    }
}

public struct HearingDoseRecord: Codable, Equatable {
    public var dateKey: String
    public var dosePercent: Double
    public var alert80Shown: Bool
    public var alert100Shown: Bool

    public static func todayDateKey() -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.locale = Locale(identifier: "en_US_POSIX")
        return df.string(from: Date())
    }

    public init(
        dateKey: String = HearingDoseRecord.todayDateKey(),
        dosePercent: Double = 0.0,
        alert80Shown: Bool = false,
        alert100Shown: Bool = false
    ) {
        self.dateKey = dateKey
        self.dosePercent = dosePercent
        self.alert80Shown = alert80Shown
        self.alert100Shown = alert100Shown
    }

    public mutating func rolloverIfNeeded() -> Bool {
        let today = Self.todayDateKey()
        if dateKey != today {
            dateKey = today
            dosePercent = 0.0
            alert80Shown = false
            alert100Shown = false
            return true
        }
        return false
    }

    public static func load(from path: String = AudioMatrixPaths.defaultHearingDosePath) -> HearingDoseRecord {
        let resolved = AudioMatrixPaths.expandTilde(path)
        let today = todayDateKey()
        if let data = try? Data(contentsOf: URL(fileURLWithPath: resolved)),
           let decoded = try? JSONDecoder().decode(HearingDoseRecord.self, from: data),
           decoded.dateKey == today {
            return decoded
        }
        return HearingDoseRecord(dateKey: today)
    }

    public func save(to path: String = AudioMatrixPaths.defaultHearingDosePath) {
        let resolved = AudioMatrixPaths.expandTilde(path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(self) else { return }
        let url = URL(fileURLWithPath: resolved)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

public enum AudioMatrixPaths {
    public static var homeDirectory: String {
        FileManager.default.homeDirectoryForCurrentUser.path
    }

    public static var appSupportDirectory: String {
        "\(homeDirectory)/Library/Application Support/AudioMatrixHub"
    }

    public static var documentsMatrixDirectory: String {
        "\(homeDirectory)/Documents/AudioMatrix"
    }

    public static var defaultConfigPath: String {
        let docsConfig = "\(documentsMatrixDirectory)/config.json"
        if FileManager.default.fileExists(atPath: docsConfig) {
            return docsConfig
        }
        return "\(appSupportDirectory)/config.json"
    }

    public static var defaultGearProfilesPath: String {
        "\(documentsMatrixDirectory)/gear_profiles.json"
    }

    public static var defaultGearDBCacheDirectory: String {
        "\(documentsMatrixDirectory)/gear_db_cache"
    }

    public static var defaultHearingDosePath: String {
        "\(documentsMatrixDirectory)/hearing_dose.json"
    }

    public static var defaultElementSessionPath: String {
        let docsSession = "\(documentsMatrixDirectory)/element/AudioMatrix_Template.els"
        if FileManager.default.fileExists(atPath: docsSession) {
            return docsSession
        }
        return "\(appSupportDirectory)/element/AudioMatrix_Template.els"
    }

    public static var defaultElementSettingsPath: String {
        "\(homeDirectory)/Library/Application Support/Kushview/Element/Element.conf"
    }

    public static func expandTilde(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}

public struct ElementConfig: Codable, Equatable {
    public var appPath: String
    public var sessionPath: String
    public var settingsPath: String
    public var oscHost: String
    public var oscPort: UInt16
    public var oscFeedbackPort: UInt16

    public init(
        appPath: String = "/Applications/Element.app",
        sessionPath: String = AudioMatrixPaths.defaultElementSessionPath,
        settingsPath: String = AudioMatrixPaths.defaultElementSettingsPath,
        oscHost: String = "127.0.0.1",
        oscPort: UInt16 = 9000,
        oscFeedbackPort: UInt16 = 9001
    ) {
        self.appPath = AudioMatrixPaths.expandTilde(appPath)
        self.sessionPath = AudioMatrixPaths.expandTilde(sessionPath)
        self.settingsPath = AudioMatrixPaths.expandTilde(settingsPath)
        self.oscHost = oscHost
        self.oscPort = oscPort
        self.oscFeedbackPort = oscFeedbackPort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.appPath = AudioMatrixPaths.expandTilde(try c.decodeIfPresent(String.self, forKey: .appPath) ?? "/Applications/Element.app")
        self.sessionPath = AudioMatrixPaths.expandTilde(try c.decodeIfPresent(String.self, forKey: .sessionPath) ?? AudioMatrixPaths.defaultElementSessionPath)
        self.settingsPath = AudioMatrixPaths.expandTilde(try c.decodeIfPresent(String.self, forKey: .settingsPath) ?? AudioMatrixPaths.defaultElementSettingsPath)
        self.oscHost = try c.decodeIfPresent(String.self, forKey: .oscHost) ?? "127.0.0.1"
        self.oscPort = try c.decodeIfPresent(UInt16.self, forKey: .oscPort) ?? 9000
        self.oscFeedbackPort = try c.decodeIfPresent(UInt16.self, forKey: .oscFeedbackPort) ?? 9001
    }
}

public struct AudioMatrixConfig: Codable, Equatable {
    public var version: String
    public var preferredInputDevice: String
    public var fallbackInputDevice: String
    public var inputGuardEnabled: Bool
    public var sampleRate: Double
    public var bufferSize: Int
    public var virtualOutputBus: String
    public var virtualMicBus: String
    public var preferredOutputDevices: [String]
    public var listenTogetherDevices: [String]
    public var builtInDSP: BuiltInDSPSettings
    public var splConfig: SPLReferenceConfig
    public var dawBundleIDs: [String]
    public var loopback: LoopbackConfig
    public var element: ElementConfig
    public var appRoutingPresets: [AppRoutingPreset]

    public static let defaultDAWBundleIDs: [String] = [
        "com.apple.logic10",
        "com.ableton.live",
        "com.cockos.reaper",
        "com.image-line.flstudio",
        "com.avid.ProTools",
        "com.steinberg.cubase",
        "com.presonus.studioone2",
        "com.apple.garageband10",
        "com.bitwig.studio"
    ]

    public static var defaultConfigPath: String {
        AudioMatrixPaths.defaultConfigPath
    }

    public init(
        version: String = "2.2.0",
        preferredInputDevice: String = "Shure MV7i",
        fallbackInputDevice: String = "MacBook Pro Microphone",
        inputGuardEnabled: Bool = true,
        sampleRate: Double = 48000,
        bufferSize: Int = 512,
        virtualOutputBus: String = "BlackHole 2ch",
        virtualMicBus: String = "MOTIV Mix Virtual",
        preferredOutputDevices: [String] = [],
        listenTogetherDevices: [String] = [],
        builtInDSP: BuiltInDSPSettings = BuiltInDSPSettings(),
        splConfig: SPLReferenceConfig = SPLReferenceConfig(),
        dawBundleIDs: [String] = AudioMatrixConfig.defaultDAWBundleIDs,
        loopback: LoopbackConfig = LoopbackConfig(),
        element: ElementConfig = ElementConfig(),
        appRoutingPresets: [AppRoutingPreset] = []
    ) {
        self.version = version
        self.preferredInputDevice = preferredInputDevice
        self.fallbackInputDevice = fallbackInputDevice
        self.inputGuardEnabled = inputGuardEnabled
        self.sampleRate = sampleRate
        self.bufferSize = bufferSize
        self.virtualOutputBus = virtualOutputBus
        self.virtualMicBus = virtualMicBus
        self.preferredOutputDevices = preferredOutputDevices
        self.listenTogetherDevices = listenTogetherDevices
        self.builtInDSP = builtInDSP
        self.splConfig = splConfig
        self.dawBundleIDs = dawBundleIDs
        self.loopback = loopback
        self.element = element
        self.appRoutingPresets = appRoutingPresets
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.version = try c.decodeIfPresent(String.self, forKey: .version) ?? "2.2.0"
        self.preferredInputDevice = try c.decodeIfPresent(String.self, forKey: .preferredInputDevice) ?? "MacBook Pro Microphone"
        self.fallbackInputDevice = try c.decodeIfPresent(String.self, forKey: .fallbackInputDevice) ?? "MacBook Pro Microphone"
        self.inputGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .inputGuardEnabled) ?? true
        self.sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 48000
        self.bufferSize = try c.decodeIfPresent(Int.self, forKey: .bufferSize) ?? 512
        self.virtualOutputBus = try c.decodeIfPresent(String.self, forKey: .virtualOutputBus) ?? "BlackHole 2ch"
        self.virtualMicBus = try c.decodeIfPresent(String.self, forKey: .virtualMicBus) ?? "MOTIV Mix Virtual"
        self.preferredOutputDevices = try c.decodeIfPresent([String].self, forKey: .preferredOutputDevices) ?? []
        self.listenTogetherDevices = try c.decodeIfPresent([String].self, forKey: .listenTogetherDevices) ?? []
        self.builtInDSP = try c.decodeIfPresent(BuiltInDSPSettings.self, forKey: .builtInDSP) ?? BuiltInDSPSettings()
        self.splConfig = try c.decodeIfPresent(SPLReferenceConfig.self, forKey: .splConfig) ?? SPLReferenceConfig()
        self.dawBundleIDs = try c.decodeIfPresent([String].self, forKey: .dawBundleIDs) ?? Self.defaultDAWBundleIDs
        self.loopback = try c.decodeIfPresent(LoopbackConfig.self, forKey: .loopback) ?? LoopbackConfig()
        self.element = try c.decodeIfPresent(ElementConfig.self, forKey: .element) ?? ElementConfig()
        self.appRoutingPresets = try c.decodeIfPresent([AppRoutingPreset].self, forKey: .appRoutingPresets) ?? []
    }

    public static func load(from path: String = AudioMatrixPaths.defaultConfigPath) -> AudioMatrixConfig {
        let resolved = AudioMatrixPaths.expandTilde(path)
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: resolved)) else {
            return AudioMatrixConfig()
        }
        let decoder = JSONDecoder()
        return (try? decoder.decode(AudioMatrixConfig.self, from: data)) ?? AudioMatrixConfig()
    }

    public func save(to path: String = AudioMatrixPaths.defaultConfigPath) throws {
        let resolved = AudioMatrixPaths.expandTilde(path)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        let url = URL(fileURLWithPath: resolved)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
