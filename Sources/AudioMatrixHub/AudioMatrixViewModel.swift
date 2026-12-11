import Foundation
import SwiftUI
import AppKit
import AudioMatrixCore

@MainActor
public final class AudioMatrixViewModel: ObservableObject {
    @Published public var config: AudioMatrixConfig
    @Published public var devices: [AudioDeviceInfo] = []
    @Published public var currentInput: AudioDeviceInfo?
    @Published public var currentOutput: AudioDeviceInfo?

    @Published public var selectedPhysicalOutputName: String = ""
    @Published public var primaryVolume: Float = 1.0
    @Published public var secondaryVolume: Float = 1.0

    @Published public var builtInDSP: BuiltInDSPSettings
    @Published public var gearLibrary: GearProfileLibrary
    @Published public var gearOverlay: GearUserOverlay
    @Published public var splConfig: SPLReferenceConfig
    @Published public var telemetry = SPLTelemetrySnapshot()
    @Published public var hearingDose: HearingDoseRecord
    @Published public var dawBundleIDs: Set<String>
    @Published public var splUnweightedDisplay: Bool = false
    @Published public var lastEqualSPLDeltaNotice: String? = nil
    @Published public var detectedKnobNotice: (dacName: String, instruction: String, dacId: String)? = nil
    @Published public var isCalibrationPinkNoiseActive: Bool = false
    @Published public var dbUpdateStatus: String? = nil
    @Published public var accessibilityTrusted: Bool = VolumeKeyInterceptor.shared.isAccessibilityTrusted()
    @Published public var isMutedByKey: Bool = false
    @Published public var externalElementDSPEnabled: Bool = false
    @Published public var listenTogetherActive: Bool = false
    @Published public var listenDeviceB: String = ""
    @Published public var pipelineStatus: NativePipelineStatus = .idle

    public var requiresNativePipeline: Bool {
        !externalElementDSPEnabled && (builtInDSP.isEnabled || splConfig.enabled)
    }

    @Published public var outputSlots: [PluginSlot] = []
    @Published public var inputSlots: [PluginSlot] = []
    @Published public var installedPlugins: [InstalledPlugin] = []
    @Published public var runningApps: [RunningAudioApp] = []
    @Published public var appRoutes: [String: String] = [:] // bundleId -> deviceUID
    @Published public var appMixerStates: [String: AppMixerState] = [:]
    @Published public var loopbackActive: Bool = false
    @Published public var loopbackTargetBus: String = CoreAudioManager.builtInVirtualMicName
    @Published public var loopbackIncludeMic: Bool = false
    @Published public var loopbackMicGain: Float = 1.8
    @Published public var loopbackSystemGain: Float = 1.0
    @Published public var loopbackAppStates: [String: LoopbackAppState] = [:]
    @Published public var blackHoleInstalled: Bool = false
    @Published public var isRecording: Bool = false
    @Published public var recordingSeconds: Int = 0
    @Published public var lastRecordingURL: URL?
    @Published public var elementInstalled: Bool = false
    @Published public var elementRunning: Bool = false

    private let coreAudio = CoreAudioManager.shared
    private let pipeline = NativeAudioPipeline.shared
    private let xmlManager: ElementXMLManager
    private let oscClient: OSCClient
    private let bridge = FineTuneBridge.shared
    private var recordUITimer: Timer?
    private var telemetryTimer: Timer?
    private var lastDoseSaveTime: Date = .distantPast
    private var equalSPLNoticeWorkItem: DispatchWorkItem?
    private var lastAutoMatchedOutputUID: String = ""
    private var preMuteMasterGainDB: Float = -18.0

    public init() {
        let loadedConfig = AudioMatrixConfig.load()
        self.config = loadedConfig
        self.builtInDSP = loadedConfig.builtInDSP
        let merged = GearProfileLibrary.loadMerged()
        let loadedGear = merged.library
        self.gearLibrary = loadedGear
        self.gearOverlay = merged.overlay
        var loadedSPL = loadedConfig.splConfig
        if let canonicalDAC = loadedGear.dacs.first(where: { $0.matchesID(loadedSPL.selectedDACId) }) {
            loadedSPL.selectedDACId = canonicalDAC.id
        } else if let firstDAC = loadedGear.dacs.first {
            loadedSPL.selectedDACId = firstDAC.id
        }
        if let canonicalHP = loadedGear.headphones.first(where: { $0.matchesID(loadedSPL.selectedHeadphoneId) }) {
            loadedSPL.selectedHeadphoneId = canonicalHP.id
        } else if let firstHP = loadedGear.headphones.first {
            loadedSPL.selectedHeadphoneId = firstHP.id
        }
        self.splConfig = loadedSPL
        self.splUnweightedDisplay = loadedSPL.showUnweightedSPL
        self.preMuteMasterGainDB = loadedSPL.masterGainDB > -59.5 ? loadedSPL.masterGainDB : -18.0
        self.isMutedByKey = (loadedSPL.masterGainDB <= -59.9)
        var loadedDose = HearingDoseRecord.load()
        _ = loadedDose.rolloverIfNeeded()
        self.hearingDose = loadedDose
        self.dawBundleIDs = Set(loadedConfig.dawBundleIDs)
        self.loopbackTargetBus = loadedConfig.loopback.virtualBusName
        self.loopbackIncludeMic = loadedConfig.loopback.includeMicrophone
        let initialMicGain: Float = (loadedConfig.version < "2.0.0" && abs(loadedConfig.loopback.micGain - 1.0) < 0.01)
            ? 1.8
            : max(0.0, min(2.5, loadedConfig.loopback.micGain))
        self.loopbackMicGain = initialMicGain
        self.pipeline.loopbackMicGain = initialMicGain
        let initialSysGain = max(0.0, min(2.0, loadedConfig.loopback.loopbackGain))
        self.loopbackSystemGain = initialSysGain
        self.pipeline.loopbackGain = initialSysGain
        self.xmlManager = ElementXMLManager(
            sessionPath: loadedConfig.element.sessionPath,
            settingsPath: loadedConfig.element.settingsPath
        )
        self.oscClient = OSCClient(
            host: loadedConfig.element.oscHost,
            port: loadedConfig.element.oscPort
        )
        self.xmlManager.ensureSessionFileExists()

        _ = coreAudio.alignAllDevicesTo48kHz()
        setupCallbacks()
        setupVolumeKeyInterceptor()
        refreshAll()
        restoreInitialDevices()

        let dac = loadedGear.dacs.first(where: { $0.id == loadedSPL.selectedDACId }) ?? GearProfileLibrary.defaultDACs[0]
        let hp = loadedGear.headphones.first(where: { $0.id == loadedSPL.selectedHeadphoneId }) ?? GearProfileLibrary.defaultHeadphones[0]
        let chainOffset = merged.overlay.calibrations.first(where: { $0.dacId == dac.id && $0.headphoneId == hp.id })?.offsetDB ?? 0.0
        let splMax = BuiltInDSPEngine.computeSPLMax(dac: dac, headphone: hp, chainOffset: chainOffset)
        pipeline.dspEngine.updateSPLConfig(loadedSPL, splMaxDB: splMax)
        pipeline.dspEngine.setHearingDosePercent(loadedDose.dosePercent)
        telemetry = pipeline.dspEngine.readTelemetry()

        if requiresNativePipeline {
            if loadedConfig.builtInDSP.isEnabled {
                applyBuiltInDSP(loadedConfig.builtInDSP, save: false)
            } else {
                restartBuiltInPipelineIfNeeded()
            }
        }
        if loadedSPL.enabled {
            startTelemetryTimer()
            if loadedSPL.volumeKeyInterceptEnabled {
                _ = VolumeKeyInterceptor.shared.start()
            }
        }
    }

    private func restoreInitialDevices() {
        let outs = physicalOutputDevices()
        if selectedPhysicalOutputName.isEmpty {
            if let cur = currentOutput, !cur.isVirtual, cur.uid != CoreAudioManager.listenTogetherUID {
                selectedPhysicalOutputName = cur.name
            } else if let pref = config.preferredOutputDevices.first(where: { name in outs.contains(where: { $0.name == name }) }) {
                selectedPhysicalOutputName = pref
            } else if let first = outs.first {
                selectedPhysicalOutputName = first.name
            }
        }
        if listenDeviceB.isEmpty {
            if let sec = config.listenTogetherDevices.dropFirst().first,
               outs.contains(where: { $0.name == sec && $0.name != selectedPhysicalOutputName }) {
                listenDeviceB = sec
            } else {
                listenDeviceB = outs.first(where: { $0.name != selectedPhysicalOutputName })?.name ?? ""
            }
        }
        syncVolumesFromDevices()
    }

    private func setupCallbacks() {
        coreAudio.onDevicesChanged = { [weak self] in
            Task { @MainActor in
                self?.refreshDevices()
            }
        }
        coreAudio.onPrimarySampleRateChanged = { [weak self] newRate in
            Task { @MainActor in
                self?.pipeline.dspEngine.setSampleRate(newRate)
            }
        }
        _ = oscClient.startListening(port: config.element.oscFeedbackPort) { [weak self] address, value in
            Task { @MainActor in
                self?.handleOSCFeedback(address: address, value: value)
            }
        }
        coreAudio.startMonitoring { [weak self] in
            self?.config ?? AudioMatrixConfig()
        }
    }

    private func setupVolumeKeyInterceptor() {
        let interceptor = VolumeKeyInterceptor.shared
        interceptor.shouldIntercept = { [weak self] in
            guard let self else { return false }
            return self.splConfig.enabled && self.splConfig.volumeKeyInterceptEnabled
        }
        interceptor.onVolumeKey = { [weak self] action in
            guard let self else { return }
            switch action {
            case .stepUp:
                if self.isMutedByKey {
                    self.isMutedByKey = false
                    self.setMasterGainDB(self.preMuteMasterGainDB)
                } else {
                    self.stepMasterGainDB(self.splConfig.volumeKeyStepDB)
                }
            case .stepDown:
                if self.isMutedByKey {
                    self.isMutedByKey = false
                    self.setMasterGainDB(self.preMuteMasterGainDB - self.splConfig.volumeKeyStepDB)
                } else {
                    self.stepMasterGainDB(-self.splConfig.volumeKeyStepDB)
                }
            case .toggleMute:
                if self.isMutedByKey {
                    self.isMutedByKey = false
                    self.setMasterGainDB(self.preMuteMasterGainDB)
                } else {
                    if self.splConfig.masterGainDB > -59.5 {
                        self.preMuteMasterGainDB = self.splConfig.masterGainDB
                    }
                    self.isMutedByKey = true
                    self.setMasterGainDB(-60.0)
                }
            }
            let targetDBA = Float(self.currentSPLMaxDB() - 14.0 + Double(self.splConfig.masterGainDB))
            VolumeHUDController.shared.show(
                masterDB: self.splConfig.masterGainDB,
                targetDBA: targetDBA,
                muted: self.isMutedByKey
            )
        }
    }

    private func handleOSCFeedback(address: String, value: Float) {
        // Handle `/element/.../node/<idOrSlug>/bypass` or `/outputgain`
        let parts = address.split(separator: "/").map(String.init)
        guard let nodeIdx = parts.firstIndex(of: "node"), nodeIdx + 2 < parts.count else { return }
        let target = parts[nodeIdx + 1]
        let prop = parts[nodeIdx + 2]

        if prop == "bypass" {
            let bypassed = value >= 0.5
            if let idx = outputSlots.firstIndex(where: { "\($0.nodeId)" == target || $0.slug == target }) {
                outputSlots[idx].bypass = bypassed
            } else if let idx = inputSlots.firstIndex(where: { "\($0.nodeId)" == target || $0.slug == target }) {
                inputSlots[idx].bypass = bypassed
            }
        } else if prop == "outputgain" {
            if let idx = outputSlots.firstIndex(where: { "\($0.nodeId)" == target || $0.slug == target }) {
                outputSlots[idx].gain = value
            } else if let idx = inputSlots.firstIndex(where: { "\($0.nodeId)" == target || $0.slug == target }) {
                inputSlots[idx].gain = value
            }
        }
    }

    public func refreshAll() {
        refreshDevices()
        refreshSlots()
        if installedPlugins.isEmpty {
            installedPlugins = xmlManager.scanInstalledPlugins()
        }
        runningApps = bridge.listRunningApps()
        appRoutes = pipeline.activeAppRoutes()
        appMixerStates = pipeline.getAppMixerStates()
        if requiresNativePipeline && pipeline.needsDAWTapRefresh(dawBundleIDs: dawBundleIDs) {
            restartBuiltInPipelineIfNeeded()
        } else if requiresNativePipeline {
            pipeline.syncPrimarySampleRate()
        }
        loopbackAppStates = pipeline.getLoopbackAppStates()
        loopbackActive = pipeline.isLoopbackActive
        isRecording = pipeline.isRecording
        if lastRecordingURL == nil {
            lastRecordingURL = pipeline.lastRecordedFileURL
        }
        blackHoleInstalled = coreAudio.isBlackHoleInstalled()
        let busOptions = loopbackBusOptions()
        if !busOptions.contains(loopbackTargetBus) {
            loopbackTargetBus = CoreAudioManager.builtInVirtualMicName
        }
        elementInstalled = bridge.isElementInstalled()
        elementRunning = bridge.isElementRunning()
    }

    public func refreshDevices() {
        devices = coreAudio.listDevices()
        currentInput = coreAudio.getDefaultInputDevice()
        currentOutput = coreAudio.getDefaultOutputDevice()
        listenTogetherActive = coreAudio.isListenTogetherActive() || (pipeline.status != .idle && listenTogetherActive)
        elementInstalled = bridge.isElementInstalled()
        elementRunning = bridge.isElementRunning()

        if let out = currentOutput {
            if out.name.localizedCaseInsensitiveContains(config.virtualOutputBus) {
                externalElementDSPEnabled = true
            } else {
                externalElementDSPEnabled = false
                if !out.isVirtual && out.uid != CoreAudioManager.listenTogetherUID {
                    selectedPhysicalOutputName = out.name
                }
            }
        }
        if requiresNativePipeline && pipeline.needsDAWTapRefresh(dawBundleIDs: dawBundleIDs) {
            restartBuiltInPipelineIfNeeded()
        } else if requiresNativePipeline {
            pipeline.syncPrimarySampleRate()
        }
        if let activeOut = devices.first(where: { $0.name == selectedPhysicalOutputName }) {
            autoMatchDACIfChanged(for: activeOut)
        }
        accessibilityTrusted = VolumeKeyInterceptor.shared.isAccessibilityTrusted()
        syncVolumesFromDevices()
    }

    public func refreshSlots() {
        let allSlots = xmlManager.loadSlotsFromSession()
        outputSlots = allSlots.filter { $0.bus == .output }
        inputSlots = allSlots.filter { $0.bus == .input }
    }

    public func physicalOutputDevices() -> [AudioDeviceInfo] {
        devices.filter {
            $0.hasOutput &&
            !$0.isVirtual &&
            $0.uid != CoreAudioManager.builtInVirtualMicUID &&
            !$0.name.localizedCaseInsensitiveContains(config.virtualOutputBus) &&
            !$0.name.localizedCaseInsensitiveContains(config.virtualMicBus) &&
            $0.uid != CoreAudioManager.listenTogetherUID
        }
    }

    private func syncVolumesFromDevices() {
        if let pri = devices.first(where: { $0.name == selectedPhysicalOutputName }) {
            primaryVolume = pri.hasHardwareVolume ? pri.volume : pipeline.primarySoftwareGain
        }
        if let sec = devices.first(where: { $0.name == listenDeviceB }) {
            secondaryVolume = sec.hasHardwareVolume ? sec.volume : pipeline.secondarySoftwareGain
        }
    }

    // MARK: - Direct 1-Click Input & Output Switching (Zero Restart)

    public func selectInputDevice(_ device: AudioDeviceInfo) {
        config.preferredInputDevice = device.name
        try? config.save()
        if coreAudio.setDefaultInputDevice(id: device.id) {
            currentInput = device
            refreshDevices()
        }
    }

    public func toggleInputGuard(_ enabled: Bool) {
        config.inputGuardEnabled = enabled
        try? config.save()
        if enabled {
            coreAudio.enforceInputGuard(config: config)
        }
    }

    public func selectPhysicalOutput(_ device: AudioDeviceInfo) {
        selectedPhysicalOutputName = device.name
        autoMatchDACIfChanged(for: device, force: true)

        if listenTogetherActive {
            coreAudio.disableListenTogether()
            listenTogetherActive = false
        }

        if externalElementDSPEnabled {
            _ = coreAudio.ensureOutputProxy(targetDeviceUIDs: [device.uid])
            _ = coreAudio.setDefaultOutputDevice(byName: config.virtualOutputBus)
        } else {
            _ = coreAudio.setDefaultOutputDevice(id: device.id)
            currentOutput = device
            if requiresNativePipeline {
                restartBuiltInPipelineIfNeeded()
            } else {
                coreAudio.setSPLHardwareVolumePin(deviceID: nil)
            }
        }
        syncVolumesFromDevices()
        refreshDevices()
    }

    // MARK: - Inline Hardware & Software Volume Controls

    public func setPrimaryVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        primaryVolume = clamped
        guard let dev = devices.first(where: { $0.name == selectedPhysicalOutputName }) else { return }

        if dev.hasHardwareVolume {
            _ = coreAudio.setDeviceVolume(dev.id, volume: clamped)
            pipeline.primarySoftwareGain = 1.0
        } else {
            pipeline.primarySoftwareGain = clamped
        }
    }

    public func setSecondaryVolume(_ volume: Float) {
        let clamped = max(0.0, min(1.0, volume))
        secondaryVolume = clamped
        guard let dev = devices.first(where: { $0.name == listenDeviceB }) else { return }

        if dev.hasHardwareVolume {
            _ = coreAudio.setDeviceVolume(dev.id, volume: clamped)
            pipeline.secondarySoftwareGain = 1.0
        } else {
            pipeline.secondarySoftwareGain = clamped
        }
    }

    // MARK: - Built-in Sound Engine (Orthogonal Speaker Sim + Tone EQ + Fine-Tuning)

    public func selectSpeakerMode(_ mode: SpeakerSimMode) {
        var next = builtInDSP
        next.applySpeakerMode(mode)
        applyBuiltInDSP(next, save: true)
    }

    public func selectEQProfile(_ profile: EQToneProfile) {
        var next = builtInDSP
        next.applyEQProfile(profile)
        applyBuiltInDSP(next, save: true)
    }

    public func updateBuiltInDSP(_ settings: BuiltInDSPSettings) {
        applyBuiltInDSP(settings, save: true)
    }

    private func applyBuiltInDSP(_ settings: BuiltInDSPSettings, save: Bool) {
        builtInDSP = settings
        config.builtInDSP = settings
        if save {
            try? config.save()
        }

        if settings.isEnabled {
            if externalElementDSPEnabled {
                setExternalElementDSP(false)
            }
            pipeline.dspEngine.updateSettings(settings)
            if pipeline.status == .idle {
                restartBuiltInPipelineIfNeeded()
            }
        } else if !splConfig.enabled {
            pipeline.stopGlobalPipeline()
            pipelineStatus = .idle
            coreAudio.setSPLHardwareVolumePin(deviceID: nil)
            if listenTogetherActive && !externalElementDSPEnabled {
                _ = coreAudio.enableListenTogether(primaryDeviceName: selectedPhysicalOutputName, secondaryDeviceName: listenDeviceB)
            }
        } else {
            pipeline.dspEngine.updateSettings(settings)
        }
    }

    private func restartBuiltInPipelineIfNeeded() {
        guard requiresNativePipeline else {
            pipeline.stopGlobalPipeline()
            pipelineStatus = .idle
            coreAudio.setSPLHardwareVolumePin(deviceID: nil)
            return
        }
        guard let pri = devices.first(where: { $0.name == selectedPhysicalOutputName }) else { return }
        let secUID = listenTogetherActive ? devices.first(where: { $0.name == listenDeviceB })?.uid : nil

        if listenTogetherActive {
            coreAudio.disableListenTogether()
        }
        if splConfig.enabled {
            pipeline.primarySoftwareGain = 1.0
            coreAudio.setSPLHardwareVolumePin(deviceID: pri.id)
            pipeline.dspEngine.updateSPLConfig(splConfig, splMaxDB: currentSPLMaxDB())
            pipeline.dspEngine.setHearingDosePercent(hearingDose.dosePercent)
        } else {
            coreAudio.setSPLHardwareVolumePin(deviceID: nil)
            pipeline.primarySoftwareGain = pri.hasHardwareVolume ? 1.0 : primaryVolume
        }
        if let sUID = secUID, let secDev = devices.first(where: { $0.uid == sUID }) {
            pipeline.secondarySoftwareGain = (secDev.hasHardwareVolume || splConfig.enabled) ? 1.0 : secondaryVolume
        }

        pipelineStatus = pipeline.startGlobalPipeline(
            primaryOutputUID: pri.uid,
            secondaryOutputUID: secUID,
            virtualBusFallbackName: config.virtualOutputBus,
            dspSettings: builtInDSP,
            dawBundleIDs: dawBundleIDs
        )
    }

    // MARK: - SPL Reference, Gear Profiles, ISO 226 Loudness, Calibration & Volume Keys

    public func currentDAC() -> DACProfile {
        gearLibrary.dacs.first(where: { $0.matchesID(splConfig.selectedDACId) })
            ?? gearLibrary.dacs.first
            ?? GearProfileLibrary.defaultDACs[0]
    }

    public func currentHeadphone() -> HeadphoneProfile {
        gearLibrary.headphones.first(where: { $0.matchesID(splConfig.selectedHeadphoneId) })
            ?? gearLibrary.headphones.first
            ?? GearProfileLibrary.defaultHeadphones[0]
    }

    public func activeCalibrationEntry() -> CalibrationEntry? {
        let dacID = currentDAC().id
        let hpID = currentHeadphone().id
        return gearOverlay.calibrations.first(where: { $0.dacId == dacID && $0.headphoneId == hpID })
    }

    public func baseSPLMaxDB() -> Double {
        BuiltInDSPEngine.computeSPLMax(dac: currentDAC(), headphone: currentHeadphone(), chainOffset: 0.0)
    }

    public func currentSPLMaxDB() -> Double {
        let chainOff = activeCalibrationEntry()?.offsetDB ?? 0.0
        return BuiltInDSPEngine.computeSPLMax(dac: currentDAC(), headphone: currentHeadphone(), chainOffset: chainOff)
    }

    private func syncSPLToEngine(save: Bool) {
        config.splConfig = splConfig
        if save {
            try? config.save()
        }
        pipeline.dspEngine.updateSPLConfig(splConfig, splMaxDB: currentSPLMaxDB())
        telemetry = pipeline.dspEngine.readTelemetry()
    }

    private func autoMatchDACIfChanged(for device: AudioDeviceInfo, force: Bool = false) {
        guard splConfig.autoDetectDACEnabled else { return }
        guard force || device.uid != lastAutoMatchedOutputUID else { return }
        lastAutoMatchedOutputUID = device.uid

        guard let matched = coreAudio.matchDAC(forDevice: device, bindings: gearOverlay.deviceDACBindings, dacs: gearLibrary.dacs) else {
            detectedKnobNotice = nil
            return
        }
        if matched.id != currentDAC().id {
            applyDACSelection(id: matched.id, persistBinding: false)
        }
        if matched.hasPhysicalKnob && !gearOverlay.dismissedKnobTips.contains(matched.id) {
            let msg = matched.knobInstruction ?? "Set physical gain/knob to Max or run 30s Calibration."
            detectedKnobNotice = (dacName: matched.name, instruction: msg, dacId: matched.id)
        } else {
            detectedKnobNotice = nil
        }
    }

    public func dismissDetectedKnobNotice() {
        if let notice = detectedKnobNotice, !gearOverlay.dismissedKnobTips.contains(notice.dacId) {
            gearOverlay.dismissedKnobTips.append(notice.dacId)
            try? gearOverlay.save()
        }
        detectedKnobNotice = nil
    }

    private func showEqualSPLNotice(_ deltaDB: Double) {
        guard abs(deltaDB) >= 0.25 else { return }
        lastEqualSPLDeltaNotice = String(format: "Auto %+.1f dB", deltaDB)
        equalSPLNoticeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.lastEqualSPLDeltaNotice = nil
        }
        equalSPLNoticeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
    }

    public func setSPLModeEnabled(_ enabled: Bool) {
        splConfig.enabled = enabled
        if enabled {
            if externalElementDSPEnabled {
                setExternalElementDSP(false)
            }
            if let pri = devices.first(where: { $0.name == selectedPhysicalOutputName }) {
                autoMatchDACIfChanged(for: pri, force: true)
            }
            syncSPLToEngine(save: true)
            if pipeline.status == .idle {
                restartBuiltInPipelineIfNeeded()
            } else if let pri = devices.first(where: { $0.name == selectedPhysicalOutputName }) {
                pipeline.primarySoftwareGain = 1.0
                coreAudio.setSPLHardwareVolumePin(deviceID: pri.id)
            }
            if splConfig.volumeKeyInterceptEnabled {
                _ = VolumeKeyInterceptor.shared.start()
                accessibilityTrusted = VolumeKeyInterceptor.shared.isAccessibilityTrusted()
            }
            startTelemetryTimer()
        } else {
            stopCalibrationPinkNoise()
            stopTelemetryTimer()
            VolumeKeyInterceptor.shared.stop()
            coreAudio.setSPLHardwareVolumePin(deviceID: nil)
            syncSPLToEngine(save: true)
            if !builtInDSP.isEnabled {
                pipeline.stopGlobalPipeline()
                pipelineStatus = .idle
                if listenTogetherActive && !externalElementDSPEnabled {
                    _ = coreAudio.enableListenTogether(primaryDeviceName: selectedPhysicalOutputName, secondaryDeviceName: listenDeviceB)
                }
            }
            syncVolumesFromDevices()
        }
    }

    public func setMasterGainDB(_ db: Float) {
        let clamped = max(-60.0, min(0.0, (db * 2.0).rounded() * 0.5))
        splConfig.masterGainDB = clamped
        if clamped > -59.5 {
            isMutedByKey = false
            preMuteMasterGainDB = clamped
        }
        syncSPLToEngine(save: true)
    }

    public func stepMasterGainDB(_ delta: Float) {
        setMasterGainDB(splConfig.masterGainDB + delta)
    }

    public func selectDAC(id: String) {
        applyDACSelection(id: id, persistBinding: true)
    }

    private func applyDACSelection(id: String, persistBinding: Bool) {
        let canonID = gearLibrary.dacs.first(where: { $0.matchesID(id) })?.id ?? id
        let oldMax = currentSPLMaxDB()
        splConfig.selectedDACId = canonID
        let newMax = currentSPLMaxDB()
        if splConfig.enabled && newMax > oldMax + 0.25 {
            let oldGain = splConfig.masterGainDB
            let nextGain = BuiltInDSPEngine.equalSPLMasterGain(oldMasterDB: oldGain, oldSPLMax: oldMax, newSPLMax: newMax)
            splConfig.masterGainDB = nextGain
            showEqualSPLNotice(Double(nextGain - oldGain))
        }
        if persistBinding, let activeOut = devices.first(where: { $0.name == selectedPhysicalOutputName }) {
            gearOverlay.deviceDACBindings[activeOut.uid] = canonID
            try? gearOverlay.save()
        }
        syncSPLToEngine(save: true)
    }

    public func selectHeadphone(id: String) {
        let canonID = gearLibrary.headphones.first(where: { $0.matchesID(id) })?.id ?? id
        let oldMax = currentSPLMaxDB()
        splConfig.selectedHeadphoneId = canonID
        let newMax = currentSPLMaxDB()
        if splConfig.enabled && newMax > oldMax + 0.25 {
            let oldGain = splConfig.masterGainDB
            let nextGain = BuiltInDSPEngine.equalSPLMasterGain(oldMasterDB: oldGain, oldSPLMax: oldMax, newSPLMax: newMax)
            splConfig.masterGainDB = nextGain
            showEqualSPLNotice(Double(nextGain - oldGain))
        }
        syncSPLToEngine(save: true)
    }

    public func updateHeadphoneCalOffset(_ offsetDB: Double) {
        let quantized = max(-6.0, min(6.0, (offsetDB * 2.0).rounded() * 0.5))
        guard let idx = gearLibrary.headphones.firstIndex(where: { $0.id == currentHeadphone().id }) else { return }
        gearLibrary.headphones[idx].calOffset = quantized
        gearOverlay.headphoneCalOffsets[gearLibrary.headphones[idx].id] = quantized
        try? gearOverlay.save()
        syncSPLToEngine(save: false)
    }

    public func togglePinnedHeadphone(_ id: String) {
        if let idx = gearOverlay.pinnedHeadphoneIDs.firstIndex(of: id) {
            gearOverlay.pinnedHeadphoneIDs.remove(at: idx)
        } else {
            gearOverlay.pinnedHeadphoneIDs.append(id)
        }
        try? gearOverlay.save()
    }

    public func filteredHeadphones(query: String) -> [HeadphoneProfile] {
        gearLibrary.filterHeadphones(query: query, pinnedIDs: gearOverlay.pinnedHeadphoneIDs)
    }

    public func addCustomDAC(name: String, vMax: Double, zOut: Double) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, vMax > 0.01 else { return }
        let id = "dac_custom_\(Int(Date().timeIntervalSince1970))"
        let profile = DACProfile(id: id, brand: "Custom", name: cleanName, vMax: vMax, zOut: max(0.0, zOut))
        gearLibrary.dacs.append(profile)
        gearOverlay.customDACs.append(profile)
        try? gearOverlay.save()
        selectDAC(id: id)
    }

    public func addCustomDACFromPower(name: String, ratedWatts: Double, loadOhms: Double, zOut: Double) {
        let computedVMax = BuiltInDSPEngine.vMaxFromPower(watts: ratedWatts, loadOhms: loadOhms)
        addCustomDAC(name: name, vMax: computedVMax, zOut: zOut)
    }

    public func addCustomHeadphone(
        name: String,
        impedance: Double,
        unit: SensitivityUnit,
        sensitivity: Double,
        calOffset: Double = 0.0
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, impedance > 0.5 else { return }
        let id = "hp_custom_\(Int(Date().timeIntervalSince1970))"
        let profile = HeadphoneProfile(
            id: id,
            brand: "Custom",
            name: cleanName,
            impedance: impedance,
            sensitivityUnit: unit,
            sensitivityValue: sensitivity,
            calOffset: calOffset
        )
        gearLibrary.headphones.append(profile)
        gearOverlay.customHeadphones.append(profile)
        if !gearOverlay.pinnedHeadphoneIDs.contains(id) {
            gearOverlay.pinnedHeadphoneIDs.insert(id, at: 0)
        }
        try? gearOverlay.save()
        selectHeadphone(id: id)
    }

    public func startCalibrationPinkNoise() {
        if !splConfig.enabled {
            setSPLModeEnabled(true)
        }
        isCalibrationPinkNoiseActive = true
        pipeline.dspEngine.setPinkNoise(enabled: true, targetDBFS: -14.0)
    }

    public func stopCalibrationPinkNoise() {
        isCalibrationPinkNoiseActive = false
        pipeline.dspEngine.setPinkNoise(enabled: false, targetDBFS: -14.0)
    }

    public func saveCalibration(refSPLdBA: Double, mode: CalibrationMode) {
        let pinkA = Double(telemetry.pinkNoiseAdBFS)
        let inferred = BuiltInDSPEngine.inferSPLMaxFromCalibration(
            refSPLdBA: refSPLdBA,
            pinkAdBFS: pinkA,
            masterGainDB: splConfig.masterGainDB
        )
        let offset = max(-45.0, min(24.0, inferred - baseSPLMaxDB()))
        let dacID = currentDAC().id
        let hpID = currentHeadphone().id
        gearOverlay.calibrations.removeAll { $0.dacId == dacID && $0.headphoneId == hpID }
        gearOverlay.calibrations.append(
            CalibrationEntry(dacId: dacID, headphoneId: hpID, offsetDB: offset, mode: mode)
        )
        try? gearOverlay.save()
        stopCalibrationPinkNoise()
        detectedKnobNotice = nil
        syncSPLToEngine(save: true)
    }

    public func clearActiveCalibration() {
        let dacID = currentDAC().id
        let hpID = currentHeadphone().id
        gearOverlay.calibrations.removeAll { $0.dacId == dacID && $0.headphoneId == hpID }
        try? gearOverlay.save()
        syncSPLToEngine(save: true)
    }

    public func setVolumeKeyInterceptEnabled(_ enabled: Bool) {
        splConfig.volumeKeyInterceptEnabled = enabled
        config.splConfig = splConfig
        try? config.save()
        if enabled && splConfig.enabled {
            if !VolumeKeyInterceptor.shared.isAccessibilityTrusted() {
                VolumeKeyInterceptor.shared.requestAccessibilityPermission()
            }
            _ = VolumeKeyInterceptor.shared.start()
        } else {
            VolumeKeyInterceptor.shared.stop()
        }
        accessibilityTrusted = VolumeKeyInterceptor.shared.isAccessibilityTrusted()
    }

    public func setVolumeKeyStepDB(_ stepDB: Float) {
        splConfig.volumeKeyStepDB = stepDB >= 0.8 ? 1.0 : 0.5
        config.splConfig = splConfig
        try? config.save()
    }

    public func openAccessibilitySettings() {
        VolumeKeyInterceptor.shared.openAccessibilitySettings()
    }

    public func checkAndUpdateGearDBFromGitHub() {
        dbUpdateStatus = "Updating..."
        Task {
            do {
                let dacsURL = URL(string: "https://raw.githubusercontent.com/Joooooooooshua/AudioMatrixHub/main/gear-db/dacs_db.json")!
                let hpsURL = URL(string: "https://raw.githubusercontent.com/Joooooooooshua/AudioMatrixHub/main/gear-db/headphones_db.json")!
                let (dData, dResp) = try await URLSession.shared.data(from: dacsURL)
                let (hData, hResp) = try await URLSession.shared.data(from: hpsURL)
                guard (dResp as? HTTPURLResponse)?.statusCode == 200,
                      (hResp as? HTTPURLResponse)?.statusCode == 200 else {
                    await MainActor.run { self.dbUpdateStatus = "Fetch failed" }
                    return
                }
                let cacheDir = AudioMatrixPaths.defaultGearDBCacheDirectory
                try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
                try dData.write(to: URL(fileURLWithPath: "\(cacheDir)/dacs_db.json"), options: .atomic)
                try hData.write(to: URL(fileURLWithPath: "\(cacheDir)/headphones_db.json"), options: .atomic)
                let merged = GearProfileLibrary.loadMerged()
                await MainActor.run {
                    self.gearLibrary = merged.library
                    self.gearOverlay = merged.overlay
                    self.dbUpdateStatus = "\(merged.library.dacs.count) DACs · \(merged.library.headphones.count) HPs"
                    self.syncSPLToEngine(save: false)
                }
            } catch {
                await MainActor.run {
                    self.dbUpdateStatus = "Offline / error"
                }
            }
        }
    }

    public func openGearProfilesJSON() {
        let path = AudioMatrixPaths.defaultGearProfilesPath
        if !FileManager.default.fileExists(atPath: path) {
            try? gearOverlay.save(to: path)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    public func setMixingBypass(_ enabled: Bool) {
        splConfig.mixingBypass = enabled
        syncSPLToEngine(save: true)
    }

    public func setLoudnessEnabled(_ enabled: Bool) {
        splConfig.loudnessEnabled = enabled
        syncSPLToEngine(save: true)
    }

    public func setLoudnessStrength(_ strength: Float) {
        splConfig.loudnessStrength = max(0.0, min(1.0, strength))
        syncSPLToEngine(save: true)
    }

    public func setSPLCeilingDB(_ db: Double) {
        splConfig.ceilingDB = max(75.0, min(105.0, db.rounded()))
        syncSPLToEngine(save: true)
    }

    public func setRefSPLdB(_ db: Double) {
        splConfig.refSPLdB = max(70.0, min(90.0, db.rounded()))
        syncSPLToEngine(save: true)
    }

    public func setCasualAGCEnabled(_ enabled: Bool) {
        splConfig.casualAGCEnabled = enabled
        syncSPLToEngine(save: true)
    }

    public func toggleSPLUnweightedDisplay() {
        splUnweightedDisplay.toggle()
        splConfig.showUnweightedSPL = splUnweightedDisplay
        config.splConfig = splConfig
        try? config.save()
    }

    public func resetHearingDoseToday() {
        hearingDose = HearingDoseRecord(dateKey: HearingDoseRecord.todayDateKey(), dosePercent: 0.0, alert80Shown: false, alert100Shown: false)
        hearingDose.save()
        pipeline.dspEngine.setHearingDosePercent(0.0)
        telemetry = pipeline.dspEngine.readTelemetry()
    }

    public func toggleDAWBundle(_ bundleID: String) {
        if dawBundleIDs.contains(bundleID) {
            dawBundleIDs.remove(bundleID)
        } else {
            dawBundleIDs.insert(bundleID)
        }
        config.dawBundleIDs = Array(dawBundleIDs).sorted()
        try? config.save()
        if pipeline.setDAWBundleIDs(dawBundleIDs) && requiresNativePipeline {
            restartBuiltInPipelineIfNeeded()
        }
    }

    private func startTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 12.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollSPLTelemetry()
            }
        }
    }

    private func stopTelemetryTimer() {
        telemetryTimer?.invalidate()
        telemetryTimer = nil
    }

    private func pollSPLTelemetry() {
        guard splConfig.enabled else { return }
        if hearingDose.rolloverIfNeeded() {
            pipeline.dspEngine.setHearingDosePercent(0.0)
            hearingDose.save()
            lastDoseSaveTime = Date()
        }
        let snap = pipeline.dspEngine.readTelemetry()
        telemetry = snap

        if snap.dosePercent > hearingDose.dosePercent {
            hearingDose.dosePercent = snap.dosePercent
        }
        var shouldSaveNow = false
        if hearingDose.dosePercent >= 80.0 && !hearingDose.alert80Shown {
            hearingDose.alert80Shown = true
            shouldSaveNow = true
            sendDoseNotification(
                title: "Hearing Dose 80%",
                body: "Reached 80% of today's WHO 80 dBA safe listening allowance."
            )
        }
        if hearingDose.dosePercent >= 100.0 && !hearingDose.alert100Shown {
            hearingDose.alert100Shown = true
            shouldSaveNow = true
            sendDoseNotification(
                title: "Hearing Dose 100%",
                body: "Reached 100% of today's WHO safe listening allowance. Lower level or rest."
            )
        }
        let now = Date()
        if shouldSaveNow || now.timeIntervalSince(lastDoseSaveTime) >= 10.0 {
            hearingDose.save()
            lastDoseSaveTime = now
        }
    }

    private func sendDoseNotification(title: String, body: String) {
        let escapedTitle = title.replacingOccurrences(of: "\"", with: "\\\"")
        let escapedBody = body.replacingOccurrences(of: "\"", with: "\\\"")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", "display notification \"\(escapedBody)\" with title \"AudioMatrixHub\" subtitle \"\(escapedTitle)\""]
        try? proc.run()
    }

    // MARK: - Dual Output (Share Audio)

    public func setListenTogether(_ enabled: Bool) {
        let outs = physicalOutputDevices()
        if !enabled {
            listenTogetherActive = false
            coreAudio.disableListenTogether()

            if externalElementDSPEnabled, let pri = outs.first(where: { $0.name == selectedPhysicalOutputName }) {
                _ = coreAudio.ensureOutputProxy(targetDeviceUIDs: [pri.uid])
                _ = coreAudio.setDefaultOutputDevice(byName: config.virtualOutputBus)
            } else if requiresNativePipeline {
                restartBuiltInPipelineIfNeeded()
            } else {
                _ = coreAudio.setDefaultOutputDevice(byName: selectedPhysicalOutputName)
            }
        } else {
            if !outs.contains(where: { $0.name == listenDeviceB && $0.name != selectedPhysicalOutputName }) {
                listenDeviceB = outs.first(where: { $0.name != selectedPhysicalOutputName })?.name ?? listenDeviceB
            }
            guard !listenDeviceB.isEmpty, listenDeviceB != selectedPhysicalOutputName else { return }

            config.listenTogetherDevices = [selectedPhysicalOutputName, listenDeviceB]
            try? config.save()
            listenTogetherActive = true

            if externalElementDSPEnabled {
                let uids = [selectedPhysicalOutputName, listenDeviceB].compactMap { name in
                    outs.first(where: { $0.name == name })?.uid
                }
                _ = coreAudio.ensureOutputProxy(targetDeviceUIDs: uids)
                _ = coreAudio.setDefaultOutputDevice(byName: config.virtualOutputBus)
            } else if requiresNativePipeline {
                restartBuiltInPipelineIfNeeded()
            } else {
                _ = coreAudio.enableListenTogether(primaryDeviceName: selectedPhysicalOutputName, secondaryDeviceName: listenDeviceB)
            }
        }
        syncVolumesFromDevices()
        refreshDevices()
    }

    // MARK: - Optional External VST3 / AU Host (Element via Dynamic Aggregate Proxy)

    public func setExternalElementDSP(_ enabled: Bool) {
        externalElementDSPEnabled = enabled
        let outs = physicalOutputDevices()

        if enabled {
            if requiresNativePipeline {
                stopTelemetryTimer()
                coreAudio.setSPLHardwareVolumePin(deviceID: nil)
                pipeline.stopGlobalPipeline()
                pipelineStatus = .idle
                builtInDSP = BuiltInDSPSettings()
                splConfig.enabled = false
                config.builtInDSP = builtInDSP
                config.splConfig = splConfig
                try? config.save()
            }

            var targetUIDs: [String] = []
            if let pri = outs.first(where: { $0.name == selectedPhysicalOutputName }) {
                targetUIDs.append(pri.uid)
            }
            if listenTogetherActive, let sec = outs.first(where: { $0.name == listenDeviceB }) {
                targetUIDs.append(sec.uid)
            }

            // Route Element through the hot-swappable Dynamic Aggregate Proxy so future headphone switches take <20ms
            let proxyCreated = coreAudio.ensureOutputProxy(targetDeviceUIDs: targetUIDs) != nil
            let elementOutTarget = proxyCreated ? CoreAudioManager.outputProxyName : selectedPhysicalOutputName

            try? xmlManager.updateElementHardwareDevices(
                inputDeviceName: config.virtualOutputBus,
                outputDeviceName: elementOutTarget,
                sampleRate: config.sampleRate,
                bufferSize: config.bufferSize
            )
            if !bridge.isElementRunning() {
                bridge.launchElement(sessionPath: config.element.sessionPath)
            } else {
                bridge.reloadElementWithSession(sessionPath: config.element.sessionPath)
            }
            _ = coreAudio.setDefaultOutputDevice(byName: config.virtualOutputBus)
        } else {
            coreAudio.destroyOutputProxy()
            if listenTogetherActive {
                _ = coreAudio.enableListenTogether(primaryDeviceName: selectedPhysicalOutputName, secondaryDeviceName: listenDeviceB)
            } else {
                _ = coreAudio.setDefaultOutputDevice(byName: selectedPhysicalOutputName)
            }
        }
        refreshDevices()
    }

    // MARK: - Dynamic Plugin Slots

    public func toggleSlotBypass(_ slot: PluginSlot) {
        let newBypass = !slot.bypass
        oscClient.setNodeBypass(bus: slot.bus, nodeId: slot.nodeId, slug: slot.slug, bypass: newBypass)
        try? xmlManager.updateSlotInSession(nodeId: slot.nodeId, bus: slot.bus, bypass: newBypass)
        refreshSlots()
    }

    public func updateSlotGain(_ slot: PluginSlot, gain: Float) {
        oscClient.setNodeGain(bus: slot.bus, nodeId: slot.nodeId, slug: slot.slug, gain: gain)
        try? xmlManager.updateSlotInSession(nodeId: slot.nodeId, bus: slot.bus, gain: gain)
        if slot.bus == .output, let idx = outputSlots.firstIndex(where: { $0.nodeId == slot.nodeId }) {
            outputSlots[idx].gain = gain
        } else if slot.bus == .input, let idx = inputSlots.firstIndex(where: { $0.nodeId == slot.nodeId }) {
            inputSlots[idx].gain = gain
        }
    }

    public func addPluginToBus(_ plugin: InstalledPlugin, bus: AudioBusType) {
        guard let _ = try? xmlManager.addPluginSlot(plugin: plugin, toBus: bus, initialBypass: false) else { return }
        refreshSlots()
        if bridge.isElementRunning() {
            bridge.reloadElementWithSession(sessionPath: config.element.sessionPath)
        }
    }

    public func removeSlot(_ slot: PluginSlot) {
        try? xmlManager.removePluginSlot(nodeId: slot.nodeId, fromBus: slot.bus)
        refreshSlots()
        if bridge.isElementRunning() {
            bridge.reloadElementWithSession(sessionPath: config.element.sessionPath)
        }
    }

    public func openElementGUI() {
        bridge.launchElement(sessionPath: config.element.sessionPath)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            self.elementRunning = self.bridge.isElementRunning()
        }
    }

    // MARK: - Output-Stage Per-App Mixer & Routing (Resettable to Default)

    public var hasCustomAppMixerChanges: Bool {
        !appMixerStates.isEmpty || !appRoutes.isEmpty
    }

    public func appVolume(for bundleId: String) -> Float {
        appMixerStates[bundleId]?.volume ?? 1.0
    }

    public func isAppMuted(_ bundleId: String) -> Bool {
        appMixerStates[bundleId]?.isMuted ?? false
    }

    public func setAppVolume(_ app: RunningAudioApp, volume: Float) {
        let existing = appMixerStates[app.bundleId]
        let clamped = max(0.0, min(2.0, volume))
        let snapped = (abs(clamped - 1.0) < 0.02 && !(existing?.isMuted ?? false) && existing?.targetDeviceUID == nil) ? 1.0 : clamped

        let nextState = AppMixerState(
            bundleId: app.bundleId,
            volume: snapped,
            isMuted: existing?.isMuted ?? false,
            targetDeviceUID: existing?.targetDeviceUID
        )
        if nextState.isDefault {
            appMixerStates.removeValue(forKey: app.bundleId)
        } else {
            appMixerStates[app.bundleId] = nextState
        }

        _ = pipeline.setAppMixerState(
            bundleID: app.bundleId,
            pid: app.pid,
            volume: nextState.volume,
            isMuted: nextState.isMuted,
            targetDeviceUID: nextState.targetDeviceUID
        )
        appRoutes = pipeline.activeAppRoutes()
    }

    public func toggleAppMute(_ app: RunningAudioApp) {
        let existing = appMixerStates[app.bundleId]
        let newMuted = !(existing?.isMuted ?? false)
        let vol = existing?.volume ?? 1.0
        let targetUID = existing?.targetDeviceUID

        let nextState = AppMixerState(
            bundleId: app.bundleId,
            volume: vol,
            isMuted: newMuted,
            targetDeviceUID: targetUID
        )
        if nextState.isDefault {
            appMixerStates.removeValue(forKey: app.bundleId)
        } else {
            appMixerStates[app.bundleId] = nextState
        }

        _ = pipeline.setAppMixerState(
            bundleID: app.bundleId,
            pid: app.pid,
            volume: nextState.volume,
            isMuted: nextState.isMuted,
            targetDeviceUID: nextState.targetDeviceUID
        )
        appRoutes = pipeline.activeAppRoutes()
    }

    public func routeApp(_ app: RunningAudioApp, toDevice device: AudioDeviceInfo?) {
        let existing = appMixerStates[app.bundleId]
        let vol = existing?.volume ?? 1.0
        let muted = existing?.isMuted ?? false
        let targetUID = device?.uid

        let nextState = AppMixerState(
            bundleId: app.bundleId,
            volume: vol,
            isMuted: muted,
            targetDeviceUID: targetUID
        )
        if nextState.isDefault {
            appMixerStates.removeValue(forKey: app.bundleId)
        } else {
            appMixerStates[app.bundleId] = nextState
        }

        _ = pipeline.setAppMixerState(
            bundleID: app.bundleId,
            pid: app.pid,
            volume: nextState.volume,
            isMuted: nextState.isMuted,
            targetDeviceUID: nextState.targetDeviceUID
        )
        appRoutes = pipeline.activeAppRoutes()
    }

    public func clearAppRoute(_ app: RunningAudioApp) {
        routeApp(app, toDevice: nil)
    }

    public func resetAllAppMixerToDefault() {
        bridge.resetAllApps()
        appMixerStates.removeAll()
        appRoutes.removeAll()
    }

    // MARK: - Loopback & Internal Audio Recorder

    public func virtualLoopbackDevices() -> [AudioDeviceInfo] {
        devices.filter { $0.hasOutput && $0.isVirtual }
    }

    public func loopbackBusOptions() -> [String] {
        var options: [String] = [CoreAudioManager.builtInVirtualMicName]
        for dev in virtualLoopbackDevices() where dev.name != CoreAudioManager.builtInVirtualMicName {
            options.append(dev.name)
        }
        return options
    }

    public func installBlackHoleDriver() {
        coreAudio.installBlackHoleViaTerminal()
    }

    private func resolvePhysicalMicID() -> UInt32? {
        if let curIn = currentInput, curIn.uid != CoreAudioManager.builtInVirtualMicUID, !curIn.isVirtual {
            return curIn.id
        }
        return devices.first(where: { $0.hasInput && !$0.isVirtual })?.id ?? coreAudio.getDefaultInputDevice()?.id
    }

    public func toggleLoopback(_ enabled: Bool) {
        if !enabled {
            pipeline.stopLoopback()
            loopbackActive = false
            refreshDevices()
            return
        }

        if !externalElementDSPEnabled,
           let curOut = coreAudio.getDefaultOutputDevice(),
           curOut.isVirtual || curOut.uid == CoreAudioManager.builtInVirtualMicUID {
            if let physDev = physicalOutputDevices().first(where: { $0.name == selectedPhysicalOutputName }) ?? physicalOutputDevices().first {
                _ = coreAudio.setDefaultOutputDevice(id: physDev.id)
            }
        }

        let selectedBus: String = loopbackBusOptions().contains(loopbackTargetBus)
            ? loopbackTargetBus
            : CoreAudioManager.builtInVirtualMicName
        loopbackTargetBus = selectedBus

        config.version = "2.0.0"
        config.loopback.virtualBusName = loopbackTargetBus
        config.loopback.includeMicrophone = loopbackIncludeMic
        config.loopback.micGain = loopbackMicGain
        config.loopback.loopbackGain = loopbackSystemGain
        try? config.save()

        pipeline.loopbackMicGain = loopbackMicGain
        pipeline.loopbackGain = loopbackSystemGain
        let micID: UInt32? = loopbackIncludeMic ? resolvePhysicalMicID() : nil

        if selectedBus == CoreAudioManager.builtInVirtualMicName {
            loopbackActive = pipeline.startLoopback(
                virtualTargetUID: CoreAudioManager.builtInVirtualMicUID,
                includeMic: loopbackIncludeMic,
                micDeviceID: micID
            )
        } else if let virtDev = devices.first(where: { $0.hasOutput && $0.name == selectedBus }) {
            loopbackActive = pipeline.startLoopback(
                virtualTargetUID: virtDev.uid,
                includeMic: loopbackIncludeMic,
                micDeviceID: micID
            )
        } else {
            loopbackActive = false
        }
        refreshDevices()
    }

    public func setLoopbackIncludeMic(_ include: Bool) {
        loopbackIncludeMic = include
        config.loopback.includeMicrophone = include
        try? config.save()
        if loopbackActive {
            toggleLoopback(true)
        }
    }

    public func setLoopbackMicGain(_ gain: Float) {
        let clamped = max(0.0, min(2.5, gain))
        loopbackMicGain = clamped
        pipeline.loopbackMicGain = clamped
        config.version = "2.0.0"
        config.loopback.micGain = clamped
        try? config.save()
    }

    public func setLoopbackSystemGain(_ gain: Float) {
        let clamped = max(0.0, min(2.0, gain))
        loopbackSystemGain = clamped
        pipeline.loopbackGain = clamped
        config.version = "2.0.0"
        config.loopback.loopbackGain = clamped
        try? config.save()
    }

    public func isAppIncludedInLoopback(_ bundleId: String) -> Bool {
        loopbackAppStates[bundleId]?.isIncluded ?? true
    }

    public func loopbackAppVolume(for bundleId: String) -> Float {
        loopbackAppStates[bundleId]?.volume ?? 1.0
    }

    public func toggleLoopbackAppIncluded(_ app: RunningAudioApp) {
        let nextIncluded = !isAppIncludedInLoopback(app.bundleId)
        let currentVol = loopbackAppVolume(for: app.bundleId)
        updateLoopbackAppState(bundleId: app.bundleId, isIncluded: nextIncluded, volume: currentVol)
    }

    public func setLoopbackAppVolume(_ app: RunningAudioApp, volume: Float) {
        let clamped = max(0.0, min(2.0, volume))
        let included = isAppIncludedInLoopback(app.bundleId)
        updateLoopbackAppState(bundleId: app.bundleId, isIncluded: included, volume: clamped)
    }

    private func updateLoopbackAppState(bundleId: String, isIncluded: Bool, volume: Float) {
        let next = LoopbackAppState(bundleId: bundleId, isIncluded: isIncluded, volume: volume)
        if next.isDefault {
            loopbackAppStates.removeValue(forKey: bundleId)
        } else {
            loopbackAppStates[bundleId] = next
        }
        pipeline.setLoopbackAppState(bundleID: bundleId, isIncluded: next.isIncluded, volume: next.volume)
    }

    public var hasCustomLoopbackMix: Bool {
        loopbackIncludeMic ||
        abs(loopbackMicGain - 1.8) > 0.02 ||
        abs(loopbackSystemGain - 1.0) > 0.02 ||
        !loopbackAppStates.isEmpty
    }

    public func resetLoopbackMixToDefault() {
        loopbackSystemGain = 1.0
        loopbackMicGain = 1.8
        loopbackAppStates.removeAll()
        pipeline.loopbackGain = 1.0
        pipeline.loopbackMicGain = 1.8
        config.version = "2.0.0"
        config.loopback.loopbackGain = 1.0
        config.loopback.micGain = 1.8
        try? config.save()
        pipeline.resetLoopbackAppStates()
    }

    public func cleanupOnQuit() {
        stopCalibrationPinkNoise()
        stopTelemetryTimer()
        VolumeKeyInterceptor.shared.stop()
        coreAudio.setSPLHardwareVolumePin(deviceID: nil)
        hearingDose.save()
        _ = pipeline.stopRecording()
        pipeline.stopLoopback()
    }

    public func toggleRecording() {
        if isRecording {
            recordUITimer?.invalidate()
            recordUITimer = nil
            if let url = pipeline.stopRecording() {
                lastRecordingURL = url
            }
            isRecording = false
            recordingSeconds = 0
        } else {
            pipeline.loopbackMicGain = loopbackMicGain
            pipeline.loopbackGain = loopbackSystemGain
            let micID = loopbackIncludeMic ? resolvePhysicalMicID() : nil
            if let url = pipeline.startRecording(to: nil, includeMic: loopbackIncludeMic, micDeviceID: micID) {
                isRecording = true
                recordingSeconds = 0
                lastRecordingURL = url
                recordUITimer?.invalidate()
                recordUITimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    Task { @MainActor in
                        self?.recordingSeconds += 1
                    }
                }
            }
        }
    }

    public func revealLastRecordingInFinder() {
        guard let url = lastRecordingURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    public func openConfigFile() {
        let path = AudioMatrixConfig.defaultConfigPath
        if !FileManager.default.fileExists(atPath: path) {
            try? config.save(to: path)
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}
