import SwiftUI
import AppKit
import AudioMatrixCore

@main
struct AudioMatrixHubApp: App {
    @StateObject private var vm = AudioMatrixViewModel()

    var body: some Scene {
        MenuBarExtra {
            AudioMatrixControlCenterView(vm: vm)
                .frame(width: 344)
        } label: {
            Image(systemName: vm.isRecording ? "record.circle.fill" : ((vm.builtInDSP.isEnabled || vm.splConfig.enabled || vm.externalElementDSPEnabled || vm.loopbackActive) ? "waveform.circle.fill" : "waveform"))
        }
        .menuBarExtraStyle(.window)
    }
}

struct AudioMatrixControlCenterView: View {
    @ObservedObject var vm: AudioMatrixViewModel
    @State private var showTuneSubMenu: Bool = false
    @State private var showLoopbackPanel: Bool = false
    @State private var showProPluginHost: Bool = false
    @State private var showAppRouting: Bool = false
    @State private var showAllRunningApps: Bool = false
    @State private var showAllLoopbackApps: Bool = false
    @State private var showSPLDetails: Bool = true
    @State private var showAddGearForm: Bool = false
    @State private var addGearIsHeadphone: Bool = true
    @State private var newGearName: String = ""
    @State private var newDACPowerMode: Bool = false
    @State private var newDACVMax: Double = 2.0
    @State private var newDACPowerWatts: Double = 0.5
    @State private var newDACLoadOhms: Double = 32.0
    @State private var newDACZOut: Double = 0.5
    @State private var newHPImpedance: Double = 32.0
    @State private var newHPUnit: SensitivityUnit = .dbPerVrms
    @State private var newHPSensitivity: Double = 106.0
    @State private var newHPCalOffset: Double = 0.0
    @State private var showHeadphonePicker: Bool = false
    @State private var hpSearchQuery: String = ""
    @State private var showDACPicker: Bool = false
    @State private var dacSearchQuery: String = ""

    private var physicalOutputs: [AudioDeviceInfo] {
        vm.physicalOutputDevices()
    }

    private var inputDevices: [AudioDeviceInfo] {
        vm.devices.filter {
            $0.hasInput &&
            !$0.name.localizedCaseInsensitiveContains(vm.config.virtualOutputBus)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // MARK: - Output

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Output")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    if vm.externalElementDSPEnabled {
                        Text("VST3 / AU Host")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.accentColor)
                    } else if vm.splConfig.enabled {
                        HStack(spacing: 5) {
                            if vm.splConfig.mixingBypass {
                                Text("Mix Bypass")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.orange)
                            } else {
                                Text("SPL Ref")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundColor(.accentColor)
                            }
                            if let deltaNotice = vm.lastEqualSPLDeltaNotice {
                                Text(deltaNotice)
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.green)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.14))
                                    .cornerRadius(3)
                            }
                        }
                    } else if vm.builtInDSP.isEnabled {
                        Text(vm.builtInDSP.summaryTitle)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.accentColor)
                    }
                }
                .padding(.horizontal, 4)

                VStack(spacing: 2) {
                    ForEach(physicalOutputs) { dev in
                        let isSelected = (vm.selectedPhysicalOutputName == dev.name)
                            || (!vm.externalElementDSPEnabled && !vm.listenTogetherActive && vm.currentOutput?.id == dev.id)
                        OutputDeviceRow(
                            device: dev,
                            isSelected: isSelected,
                            volume: Binding(
                                get: { vm.primaryVolume },
                                set: { vm.setPrimaryVolume($0) }
                            ),
                            splModeEnabled: vm.splConfig.enabled,
                            masterGainDB: vm.splConfig.masterGainDB,
                            onMasterGainChange: { vm.setMasterGainDB($0) },
                            onMasterStep: { vm.stepMasterGainDB($0) },
                            onSelect: { vm.selectPhysicalOutput(dev) }
                        )
                    }
                }
                .padding(4)
                .background(Color.primary.opacity(0.04))
                .cornerRadius(8)

                // Share Audio (Dual Output) + Independent Secondary Volume Slider
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Toggle(isOn: Binding(
                            get: { vm.listenTogetherActive },
                            set: { vm.setListenTogether($0) }
                        )) {
                            HStack(spacing: 6) {
                                Image(systemName: "person.2.wave.2")
                                    .frame(width: 14)
                                Text("Share Audio (Dual Output)")
                                    .font(.system(size: 12, weight: .medium))
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)

                        Spacer()

                        if vm.listenTogetherActive {
                            Picker("", selection: Binding(
                                get: { vm.listenDeviceB },
                                set: { newDev in
                                    vm.listenDeviceB = newDev
                                    vm.setListenTogether(true)
                                }
                            )) {
                                ForEach(physicalOutputs.filter { $0.name != vm.selectedPhysicalOutputName }, id: \.name) { d in
                                    Text(d.name).tag(d.name)
                                }
                            }
                            .labelsHidden()
                            .controlSize(.small)
                            .frame(width: 132)
                        }
                    }

                    if vm.listenTogetherActive, !vm.listenDeviceB.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "headphones")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .frame(width: 14)
                            Text(vm.listenDeviceB)
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .frame(maxWidth: 90, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(vm.secondaryVolume) },
                                    set: { vm.setSecondaryVolume(Float($0)) }
                                ),
                                in: 0.0...1.0
                            )
                            .controlSize(.mini)
                            Text("\(Int((vm.secondaryVolume * 100).rounded()))%")
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                                .frame(width: 30, alignment: .trailing)
                        }
                        .padding(.leading, 4)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
            }

            Divider()

            // MARK: - SPL Reference & Hearing Guard

            splReferenceSection

            Divider()

            // MARK: - Built-in Sound

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Built-in Sound")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showTuneSubMenu.toggle()
                        }
                    }) {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 10))
                            Text("Tune")
                                .font(.system(size: 10, weight: .medium))
                            Image(systemName: showTuneSubMenu ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundColor(showTuneSubMenu ? .accentColor : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(showTuneSubMenu ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.06))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)

                // Row 1: Orthogonal Speaker / Spatial Simulation
                HStack(spacing: 4) {
                    Text("Speaker")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 48, alignment: .leading)

                    ForEach(SpeakerSimMode.allCases) { mode in
                        let isSelected = (vm.builtInDSP.speakerMode == mode && !vm.externalElementDSPEnabled)
                        Button(action: { vm.selectSpeakerMode(mode) }) {
                            Text(mode.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                                .foregroundColor(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(mode.subtitle)
                    }
                }

                // Row 2: Orthogonal Universal Tone EQ Profiles
                HStack(spacing: 4) {
                    Text("Tone EQ")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 48, alignment: .leading)

                    ForEach(EQToneProfile.allCases) { profile in
                        let isSelected = (vm.builtInDSP.eqProfile == profile && !vm.externalElementDSPEnabled)
                        Button(action: { vm.selectEQProfile(profile) }) {
                            Text(profile.title)
                                .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.06))
                                )
                                .foregroundColor(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                        .help(profile.subtitle)
                    }
                }

                if vm.pipelineStatus == .permissionRequired {
                    Text("Enable System Audio Recording in Privacy & Security, or install BlackHole 2ch.")
                        .font(.system(size: 10))
                        .foregroundColor(.orange)
                        .padding(.horizontal, 4)
                }

                if showTuneSubMenu {
                    builtInTuneSubMenu
                }
            }

            Divider()

            // MARK: - Input

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Input")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: { vm.toggleInputGuard(!vm.config.inputGuardEnabled) }) {
                        HStack(spacing: 4) {
                            Image(systemName: vm.config.inputGuardEnabled ? "lock.fill" : "lock.open")
                                .font(.system(size: 10))
                            Text(vm.config.inputGuardEnabled ? "BT Mic Guard On" : "BT Mic Guard Off")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(vm.config.inputGuardEnabled ? .accentColor : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(vm.config.inputGuardEnabled ? Color.accentColor.opacity(0.12) : Color.clear)
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .help("Prevents Bluetooth headsets from hijacking your microphone input")
                }
                .padding(.horizontal, 4)

                VStack(spacing: 2) {
                    ForEach(inputDevices) { dev in
                        let isSelected = (vm.currentInput?.id == dev.id)
                        DeviceRowButton(
                            icon: dev.sfSymbolName,
                            title: dev.name,
                            subtitle: dev.transportType,
                            isSelected: isSelected
                        ) {
                            vm.selectInputDevice(dev)
                        }
                    }
                }
                .padding(4)
                .background(Color.primary.opacity(0.04))
                .cornerRadius(8)
            }

            Divider()

            // MARK: - Mixer & Routing Panels

            VStack(alignment: .leading, spacing: 6) {
                SectionDisclosureRow(
                    icon: "slider.vertical.3",
                    title: "App Mixer & Routing",
                    badge: vm.hasCustomAppMixerChanges ? "\(vm.appMixerStates.count) Custom" : "Default",
                    isExpanded: $showAppRouting,
                    resetTitle: "Reset to Default",
                    resetEnabled: vm.hasCustomAppMixerChanges,
                    onReset: { vm.resetAllAppMixerToDefault() }
                )

                if showAppRouting {
                    perAppRoutingPanel
                }

                SectionDisclosureRow(
                    icon: "record.circle",
                    title: "Loopback & Recorder",
                    badge: vm.isRecording ? formatDuration(vm.recordingSeconds) : (vm.loopbackActive ? "Live" : "Off"),
                    isExpanded: $showLoopbackPanel
                )

                if showLoopbackPanel {
                    loopbackAndRecorderPanel
                }

                SectionDisclosureRow(
                    icon: "puzzlepiece.extension",
                    title: "External VST3 / AU Chain",
                    badge: vm.externalElementDSPEnabled ? "Active" : "Optional",
                    isExpanded: $showProPluginHost
                )

                if showProPluginHost {
                    proPluginHostPanel
                }
            }

            Divider()

            // MARK: - Footer

            HStack {
                Button(action: { vm.refreshAll() }) {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                        Text("Refresh")
                    }
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)

                Spacer()

                Button(action: { vm.openConfigFile() }) {
                    Text("Config")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)

            Text("·")
                    .foregroundColor(.secondary)

                Button(action: {
                    vm.cleanupOnQuit()
                    NSApplication.shared.terminate(nil)
                }) {
                    Text("Quit")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 4)
        }
        .padding(12)
        .onAppear {
            vm.refreshAll()
        }
        .onChange(of: showAppRouting) { _, expanded in
            if expanded {
                vm.refreshAll()
            }
        }
        .onChange(of: showLoopbackPanel) { _, expanded in
            if expanded {
                vm.refreshAll()
            }
        }
    }

    // MARK: - SPL Reference & Hearing Guard

    private var splReferenceSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Toggle(isOn: Binding(
                    get: { vm.splConfig.enabled },
                    set: { vm.setSPLModeEnabled($0) }
                )) {
                    Text("SPL Reference")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Spacer()

                if vm.splConfig.enabled {
                    Button(action: { vm.setMixingBypass(!vm.splConfig.mixingBypass) }) {
                        Text("Mix Bypass")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(vm.splConfig.mixingBypass ? Color.orange : Color.primary.opacity(0.07))
                            .foregroundColor(vm.splConfig.mixingBypass ? .white : .primary)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: { CalibrationWizardWindowController.shared.open(vm: vm) }) {
                        Text("Calibrate")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(vm.isCalibrationPinkNoiseActive ? Color.red.opacity(0.18) : Color.primary.opacity(0.06))
                            .foregroundColor(vm.isCalibrationPinkNoiseActive ? .red : .secondary)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.12)) {
                            showAddGearForm.toggle()
                        }
                    }) {
                        Text("Gear +")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(showAddGearForm ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06))
                            .foregroundColor(showAddGearForm ? .accentColor : .secondary)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)

                    Button(action: { vm.openGearProfilesJSON() }) {
                        Text("JSON")
                            .font(.system(size: 10, weight: .medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06))
                            .foregroundColor(.secondary)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)

            if vm.splConfig.enabled {
                if let knob = vm.detectedKnobNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "dial.medium")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                        Text("\(knob.dacName): confirm Gain & knob at Max")
                            .font(.system(size: 9.5))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button("Calibrate") {
                            CalibrationWizardWindowController.shared.open(vm: vm)
                        }
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(.accentColor)
                        .buttonStyle(.plain)
                        Button(action: { vm.dismissDetectedKnobNotice() }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.10))
                    .cornerRadius(5)
                }

                let liveVal = vm.splUnweightedDisplay ? vm.telemetry.shortTermUnweighted : vm.telemetry.shortTermDBA
                let peakVal = vm.splUnweightedDisplay ? vm.telemetry.fastPeakUnweighted : vm.telemetry.fastPeakDBA
                let splColor: Color = liveVal >= 82.0 ? .red : (liveVal >= 75.0 ? .orange : .green)
                let curDAC = vm.currentDAC()
                let curHP = vm.currentHeadphone()

                // Telemetry Meter Strip
                HStack(spacing: 8) {
                    Button(action: { vm.toggleSPLUnweightedDisplay() }) {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text(String(format: "%.1f", max(0.0, liveVal)))
                                .font(.system(size: 16, weight: .bold).monospacedDigit())
                                .foregroundColor(splColor)
                            Text(vm.splUnweightedDisplay ? "dB SPL" : "dBA")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                        }
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(String(format: "Peak %.1f", max(0.0, peakVal)))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundColor(.secondary)
                            Button(action: { vm.resetHearingDoseToday() }) {
                                Text(String(format: "WHO %.0f%%", vm.hearingDose.dosePercent))
                                    .font(.system(size: 10, weight: vm.hearingDose.dosePercent >= 80.0 ? .semibold : .regular).monospacedDigit())
                                    .foregroundColor(vm.hearingDose.dosePercent >= 80.0 ? .red : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Click to reset today's WHO dose")

                            if let cal = vm.activeCalibrationEntry() {
                                Text(cal.mode.badgeLabel)
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundColor(.green)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.green.opacity(0.14))
                                    .cornerRadius(3)
                            }
                        }
                        HStack(spacing: 5) {
                            Text(String(format: "Max %.1f · Target %.0f", vm.currentSPLMaxDB(), vm.telemetry.targetSPLDB))
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundColor(.secondary)
                            if curDAC.impedanceVoltageTiers != nil {
                                let effV = curDAC.effectiveVMax(forImpedance: curHP.impedance)
                                Text(String(format: "%.2fV", effV))
                                    .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                                    .foregroundColor(.accentColor)
                            }
                        }
                    }

                    Spacer()

                    if vm.telemetry.limiterGRdB < -0.1 {
                        Text(String(format: "GR %.1f dB", vm.telemetry.limiterGRdB))
                            .font(.system(size: 9, weight: .semibold).monospacedDigit())
                            .foregroundColor(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.red)
                            .cornerRadius(4)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.04))
                .cornerRadius(7)

                // Search-to-Select Gear Pickers
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        Text("DAC")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 58, alignment: .leading)
                        Button(action: { showDACPicker.toggle() }) {
                            HStack {
                                Text(curDAC.name)
                                    .font(.system(size: 11))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showDACPicker, arrowEdge: .trailing) {
                            dacSearchPopover
                        }
                    }

                    HStack(spacing: 6) {
                        Text("Headphone")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 58, alignment: .leading)
                        Button(action: { showHeadphonePicker.toggle() }) {
                            HStack {
                                Text(curHP.displayName)
                                    .font(.system(size: 11))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text("\(Int(curHP.impedance.rounded()))Ω")
                                    .font(.system(size: 9.5).monospacedDigit())
                                    .foregroundColor(.secondary)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.system(size: 9))
                                    .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(Color.primary.opacity(0.05))
                            .cornerRadius(5)
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showHeadphonePicker, arrowEdge: .trailing) {
                            headphoneSearchPopover
                        }
                    }
                }

                // Inline Add Custom Gear Form
                if showAddGearForm {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 6) {
                            Picker("", selection: $addGearIsHeadphone) {
                                Text("Headphone").tag(true)
                                Text("DAC").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .controlSize(.mini)
                        }

                        TextField(addGearIsHeadphone ? "Model name" : "DAC mode name", text: $newGearName)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 11))

                        if addGearIsHeadphone {
                            HStack(spacing: 6) {
                                Text("Ω")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                TextField("32", value: $newHPImpedance, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10))
                                    .frame(width: 48)
                                Picker("", selection: $newHPUnit) {
                                    Text("dB/V").tag(SensitivityUnit.dbPerVrms)
                                    Text("dB/mW").tag(SensitivityUnit.dbPerMw)
                                }
                                .labelsHidden()
                                .controlSize(.mini)
                                .frame(width: 72)
                                TextField("106", value: $newHPSensitivity, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10))
                                    .frame(width: 54)
                                Button("Add") {
                                    vm.addCustomHeadphone(
                                        name: newGearName,
                                        impedance: newHPImpedance,
                                        unit: newHPUnit,
                                        sensitivity: newHPSensitivity,
                                        calOffset: newHPCalOffset
                                    )
                                    newGearName = ""
                                    showAddGearForm = false
                                }
                                .controlSize(.mini)
                            }
                        } else {
                            HStack(spacing: 5) {
                                Picker("", selection: $newDACPowerMode) {
                                    Text("Vrms").tag(false)
                                    Text("W@Ω").tag(true)
                                }
                                .labelsHidden()
                                .controlSize(.mini)
                                .frame(width: 62)

                                if newDACPowerMode {
                                    TextField("W", value: $newDACPowerWatts, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10))
                                        .frame(width: 46)
                                    TextField("Ω", value: $newDACLoadOhms, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10))
                                        .frame(width: 42)
                                } else {
                                    TextField("Vrms", value: $newDACVMax, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10))
                                        .frame(width: 54)
                                }
                                Text("Z")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                                TextField("0.5", value: $newDACZOut, format: .number)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 10))
                                    .frame(width: 38)
                                Button("Add") {
                                    if newDACPowerMode {
                                        vm.addCustomDACFromPower(
                                            name: newGearName,
                                            ratedWatts: newDACPowerWatts,
                                            loadOhms: newDACLoadOhms,
                                            zOut: newDACZOut
                                        )
                                    } else {
                                        vm.addCustomDAC(name: newGearName, vMax: newDACVMax, zOut: newDACZOut)
                                    }
                                    newGearName = ""
                                    showAddGearForm = false
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                    .padding(6)
                    .background(Color.primary.opacity(0.04))
                    .cornerRadius(6)
                }

                // ISO 226 & Ceiling Controls
                VStack(spacing: 5) {
                    HStack(spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { vm.splConfig.loudnessEnabled },
                            set: { vm.setLoudnessEnabled($0) }
                        )) {
                            Text("ISO 226")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(vm.splConfig.mixingBypass)

                        Slider(
                            value: Binding(
                                get: { Double(vm.splConfig.loudnessStrength) },
                                set: { vm.setLoudnessStrength(Float($0)) }
                            ),
                            in: 0.0...1.0
                        )
                        .controlSize(.mini)
                        .disabled(!vm.splConfig.loudnessEnabled || vm.splConfig.mixingBypass)

                        let pct = Int((vm.splConfig.loudnessStrength * 100).rounded())
                        let isoLabel: String = {
                            if !vm.splConfig.loudnessEnabled || vm.splConfig.mixingBypass {
                                return "\(pct)% · Off"
                            } else if vm.telemetry.loudnessBassDB > 0.15 {
                                return String(format: "%d%% · +%.1f dB", pct, vm.telemetry.loudnessBassDB)
                            } else {
                                return "\(pct)% · Flat"
                            }
                        }()
                        Text(isoLabel)
                            .font(.system(size: 9.5).monospacedDigit())
                            .foregroundColor(vm.telemetry.loudnessBassDB > 0.15 && !vm.splConfig.mixingBypass ? .accentColor : .secondary)
                            .frame(width: 78, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Text("Ceiling")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 58, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { vm.splConfig.ceilingDB },
                                set: { vm.setSPLCeilingDB($0) }
                            ),
                            in: 75.0...105.0,
                            step: 1.0
                        )
                        .controlSize(.mini)

                        if vm.splConfig.ceilingDB < Double(vm.telemetry.targetSPLDB) + 12.0 {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9.5))
                                .foregroundColor(.orange)
                                .help("Ceiling limits instantaneous peaks; leave 12–15 dB above average listening level to avoid compressing drum transients.")
                        }

                        Text("\(Int(vm.splConfig.ceilingDB.rounded())) dB")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Text("Cal Offset")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .frame(width: 58, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { vm.currentHeadphone().calOffset },
                                set: { vm.updateHeadphoneCalOffset($0) }
                            ),
                            in: -6.0...6.0,
                            step: 0.5
                        )
                        .controlSize(.mini)
                        Text(String(format: "%+.1f dB", vm.currentHeadphone().calOffset))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack(spacing: 8) {
                        Toggle(isOn: Binding(
                            get: { vm.splConfig.casualAGCEnabled },
                            set: { vm.setCasualAGCEnabled($0) }
                        )) {
                            Text("Casual AGC")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .disabled(vm.splConfig.mixingBypass)

                        Spacer()

                        Text("Ref \(Int(vm.splConfig.refSPLdB.rounded())) dB")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                        Stepper("", value: Binding(
                            get: { vm.splConfig.refSPLdB },
                            set: { vm.setRefSPLdB($0) }
                        ), in: 70.0...90.0, step: 1.0)
                        .labelsHidden()
                        .controlSize(.mini)
                    }

                    HStack(spacing: 6) {
                        Toggle(isOn: Binding(
                            get: { vm.splConfig.volumeKeyInterceptEnabled },
                            set: { vm.setVolumeKeyInterceptEnabled($0) }
                        )) {
                            Text("Volume Keys")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .toggleStyle(.switch)
                        .controlSize(.mini)

                        if vm.splConfig.volumeKeyInterceptEnabled {
                            Button(action: {
                                vm.setVolumeKeyStepDB(vm.splConfig.volumeKeyStepDB < 0.8 ? 1.0 : 0.5)
                            }) {
                                Text(String(format: "%.1f dB", vm.splConfig.volumeKeyStepDB))
                                    .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.07))
                                    .cornerRadius(4)
                            }
                            .buttonStyle(.plain)

                            if !vm.accessibilityTrusted {
                                Button("Grant Access") {
                                    vm.openAccessibilitySettings()
                                }
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundColor(.orange)
                                .buttonStyle(.plain)
                            }
                        }

                        Spacer()

                        Button(action: { vm.checkAndUpdateGearDBFromGitHub() }) {
                            Text(vm.dbUpdateStatus ?? "Update DB")
                                .font(.system(size: 9.5))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private var dacSearchPopover: some View {
        let q = dacSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let list = q.isEmpty ? vm.gearLibrary.dacs : vm.gearLibrary.dacs.filter {
            $0.name.lowercased().contains(q) || $0.brand.lowercased().contains(q)
        }
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search \(vm.gearLibrary.dacs.count) DACs / Interfaces...", text: $dacSearchQuery)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(list) { dac in
                        let selected = dac.id == vm.currentDAC().id
                        Button(action: {
                            vm.selectDAC(id: dac.id)
                            showDACPicker = false
                        }) {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dac.name)
                                        .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text(String(format: "%.2f Vrms · Zout %.1fΩ", dac.vMax, dac.zOut))
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.accentColor)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 240)
        }
        .padding(10)
        .frame(width: 290)
    }

    private var headphoneSearchPopover: some View {
        let results = vm.filteredHeadphones(query: hpSearchQuery)
        let pinnedSet = Set(vm.gearOverlay.pinnedHeadphoneIDs)
        return VStack(alignment: .leading, spacing: 6) {
            TextField("Search \(vm.gearLibrary.headphones.count) headphones / IEMs...", text: $hpSearchQuery)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(results.prefix(80)) { hp in
                        let selected = hp.id == vm.currentHeadphone().id
                        let isPinned = pinnedSet.contains(hp.id)
                        HStack(spacing: 6) {
                            Button(action: { vm.togglePinnedHeadphone(hp.id) }) {
                                Image(systemName: isPinned ? "star.fill" : "star")
                                    .font(.system(size: 10))
                                    .foregroundColor(isPinned ? .yellow : .secondary.opacity(0.5))
                            }
                            .buttonStyle(.plain)

                            Button(action: {
                                vm.selectHeadphone(id: hp.id)
                                showHeadphonePicker = false
                            }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(hp.displayName)
                                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        Text(String(format: "%.0fΩ · %.1f %@", hp.impedance, hp.sensitivityValue, hp.sensitivityUnit.rawValue))
                                            .font(.system(size: 9.5).monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundColor(.accentColor)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 4)
                        .background(selected ? Color.accentColor.opacity(0.12) : Color.clear)
                        .cornerRadius(4)
                    }
                }
            }
            .frame(height: 280)
        }
        .padding(10)
        .frame(width: 300)
    }

    // MARK: - Built-in Sound Fine-Tuning Sub-Menu

    private var builtInTuneSubMenu: some View {
        VStack(alignment: .leading, spacing: 7) {
            DSPSliderRow(
                label: "Speaker Crossfeed",
                valueText: "\(Int((vm.builtInDSP.crossfeedAmount * 100).rounded()))%",
                value: Binding(
                    get: { Double(vm.builtInDSP.crossfeedAmount) },
                    set: { val in
                        var s = vm.builtInDSP
                        s.crossfeedAmount = Float(val)
                        vm.updateBuiltInDSP(s)
                    }
                ),
                range: 0.0...1.0
            )

            DSPSliderRow(
                label: "Room Ambience",
                valueText: "\(Int((vm.builtInDSP.roomAmbience * 100).rounded()))%",
                value: Binding(
                    get: { Double(vm.builtInDSP.roomAmbience) },
                    set: { val in
                        var s = vm.builtInDSP
                        s.roomAmbience = Float(val)
                        vm.updateBuiltInDSP(s)
                    }
                ),
                range: 0.0...1.0
            )

            DSPSliderRow(
                label: "Bass (110 Hz)",
                valueText: String(format: "%+.1f dB", vm.builtInDSP.bassTiltDB),
                value: Binding(
                    get: { Double(vm.builtInDSP.bassTiltDB) },
                    set: { val in
                        var s = vm.builtInDSP
                        s.bassTiltDB = Float(val)
                        vm.updateBuiltInDSP(s)
                    }
                ),
                range: -6.0...6.0
            )

            DSPSliderRow(
                label: "Mid (2.5 kHz)",
                valueText: String(format: "%+.1f dB", vm.builtInDSP.midTiltDB),
                value: Binding(
                    get: { Double(vm.builtInDSP.midTiltDB) },
                    set: { val in
                        var s = vm.builtInDSP
                        s.midTiltDB = Float(val)
                        vm.updateBuiltInDSP(s)
                    }
                ),
                range: -6.0...6.0
            )

            DSPSliderRow(
                label: "Treble (7.0 kHz)",
                valueText: String(format: "%+.1f dB", vm.builtInDSP.trebleTiltDB),
                value: Binding(
                    get: { Double(vm.builtInDSP.trebleTiltDB) },
                    set: { val in
                        var s = vm.builtInDSP
                        s.trebleTiltDB = Float(val)
                        vm.updateBuiltInDSP(s)
                    }
                ),
                range: -6.0...6.0
            )

            Toggle(isOn: Binding(
                get: { vm.builtInDSP.safeHeadroomLimiter },
                set: { val in
                    var s = vm.builtInDSP
                    s.safeHeadroomLimiter = val
                    vm.updateBuiltInDSP(s)
                }
            )) {
                Text("Safe Headroom Soft Limiter")
                    .font(.system(size: 11))
            }
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        .padding(8)
        .background(Color.primary.opacity(0.03))
        .cornerRadius(8)
    }

    // MARK: - Optional External VST3 / AU Host (Element)

    private var proPluginHostPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle(isOn: Binding(
                    get: { vm.externalElementDSPEnabled },
                    set: { vm.setExternalElementDSP($0) }
                )) {
                    Text("Route via Element Host")
                        .font(.system(size: 11, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.mini)

                Spacer()

                if vm.elementInstalled {
                    Button(action: { vm.openElementGUI() }) {
                        HStack(spacing: 3) {
                            Text("Open")
                            Image(systemName: "arrow.up.forward.app")
                        }
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.08))
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("Element not installed")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }
            }

            if !vm.blackHoleInstalled {
                HStack(spacing: 6) {
                    Text("BlackHole 2ch needed only for Element host")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: { vm.installBlackHoleDriver() }) {
                        Text("Install BlackHole 2ch")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12))
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }

            slotGroupView(title: "Output Chain", bus: .output, slots: vm.outputSlots)
            slotGroupView(title: "Mic Input Chain", bus: .input, slots: vm.inputSlots)
        }
        .padding(8)
        .background(Color.primary.opacity(0.03))
        .cornerRadius(8)
    }

    private func slotGroupView(title: String, bus: AudioBusType, slots: [PluginSlot]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Menu {
                    Menu("VST3") {
                        ForEach(vm.installedPlugins.filter { $0.format == "VST3" }) { p in
                            Button(p.name) { vm.addPluginToBus(p, bus: bus) }
                        }
                    }
                    Menu("AudioUnit") {
                        ForEach(vm.installedPlugins.filter { $0.format == "AudioUnit" }) { p in
                            Button(p.name) { vm.addPluginToBus(p, bus: bus) }
                        }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                }
                .menuStyle(.borderlessButton)
                .frame(width: 20)
            }

            if slots.isEmpty {
                Text("Direct pass-through (no plugins)")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 2)
            } else {
                ForEach(slots) { slot in
                    HStack(spacing: 6) {
                        Button(action: { vm.toggleSlotBypass(slot) }) {
                            Image(systemName: slot.bypass ? "circle" : "checkmark.circle.fill")
                                .foregroundColor(slot.bypass ? .secondary : .accentColor)
                                .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)

                        Text(slot.name)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(slot.bypass ? .secondary : .primary)
                            .lineLimit(1)

                        Spacer()

                        Button(action: { vm.removeSlot(slot) }) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }

    // MARK: - Loopback & Internal Audio Recorder

    private var loopbackAndRecorderPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            // 1. Live Virtual Mic Loopback Header + Independent Reset Mix
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Toggle(isOn: Binding(
                        get: { vm.loopbackActive },
                        set: { vm.toggleLoopback($0) }
                    )) {
                        Text("Loopback to Virtual Input")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .toggleStyle(.switch)
                    .controlSize(.mini)

                    Spacer()

                    Button(action: { vm.resetLoopbackMixToDefault() }) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.counterclockwise")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Reset Mix")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .foregroundColor(vm.hasCustomLoopbackMix ? .accentColor : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(vm.hasCustomLoopbackMix ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                    .disabled(!vm.hasCustomLoopbackMix)
                }

                let busOptions = vm.loopbackBusOptions()
                HStack(spacing: 6) {
                    Text("Target Bus")
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                    Spacer()
                    Picker("", selection: Binding(
                        get: { vm.loopbackTargetBus },
                        set: { newBus in
                            vm.loopbackTargetBus = newBus
                            if vm.loopbackActive {
                                vm.toggleLoopback(true)
                            }
                        }
                    )) {
                        ForEach(busOptions, id: \.self) { name in
                            Text(name == CoreAudioManager.builtInVirtualMicName ? "AudioMatrix Virtual Mic (Built-in)" : name)
                                .tag(name)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 195)
                }

                if !vm.blackHoleInstalled {
                    HStack(spacing: 6) {
                        Text("Install BlackHole 2ch for multi-app loopback gains.")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        Spacer()
                        Button(action: { vm.installBlackHoleDriver() }) {
                            Text("Install BlackHole 2ch")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.12))
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // 2. Independent Loopback & Recorder Source Mixer
            VStack(alignment: .leading, spacing: 5) {
                // Channel 1: Microphone Input
                HStack(spacing: 6) {
                    Button(action: { vm.setLoopbackIncludeMic(!vm.loopbackIncludeMic) }) {
                        Image(systemName: vm.loopbackIncludeMic ? "checkmark.square.fill" : "square")
                            .font(.system(size: 11))
                            .foregroundColor(vm.loopbackIncludeMic ? .accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Include Microphone in Loopback & Recording")

                    Image(systemName: "mic.fill")
                        .font(.system(size: 10))
                        .foregroundColor(vm.loopbackIncludeMic ? .accentColor : .secondary)
                        .frame(width: 12)

                    Text(vm.currentInput?.name ?? "Microphone")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(vm.loopbackIncludeMic ? .primary : .secondary)
                        .lineLimit(1)
                        .frame(width: 82, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(vm.loopbackMicGain) },
                            set: { vm.setLoopbackMicGain(Float($0)) }
                        ),
                        in: 0.0...2.5
                    )
                    .controlSize(.mini)
                    .disabled(!vm.loopbackIncludeMic)

                    Button(action: { vm.setLoopbackMicGain(1.8) }) {
                        Text("\(Int((vm.loopbackMicGain * 100).rounded()))%")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(vm.loopbackIncludeMic ? (abs(vm.loopbackMicGain - 1.8) > 0.02 ? .accentColor : .primary) : .secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                }

                // Channel 2: System Audio Master
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.square.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.accentColor)

                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 10))
                        .foregroundColor(.primary)
                        .frame(width: 12)

                    Text("System Audio")
                        .font(.system(size: 10, weight: .medium))
                        .lineLimit(1)
                        .frame(width: 82, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { Double(vm.loopbackSystemGain) },
                            set: { vm.setLoopbackSystemGain(Float($0)) }
                        ),
                        in: 0.0...2.0
                    )
                    .controlSize(.mini)

                    Button(action: { vm.setLoopbackSystemGain(1.0) }) {
                        Text("\(Int((vm.loopbackSystemGain * 100).rounded()))%")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(abs(vm.loopbackSystemGain - 1.0) > 0.02 ? .accentColor : .secondary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    .buttonStyle(.plain)
                }

                // Per-App Loopback Channels (include/exclude + independent Loopback volume)
                let lbApps = showAllLoopbackApps ? Array(vm.runningApps.prefix(10)) : Array(vm.runningApps.prefix(5))
                if !lbApps.isEmpty {
                    ForEach(lbApps) { app in
                        let included = vm.isAppIncludedInLoopback(app.bundleId)
                        let lbVol = vm.loopbackAppVolume(for: app.bundleId)
                        HStack(spacing: 6) {
                            Button(action: { vm.toggleLoopbackAppIncluded(app) }) {
                                Image(systemName: included ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 11))
                                    .foregroundColor(included ? .accentColor : .secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Include \(app.name) in Loopback & Recording")

                            if let icon = app.icon {
                                Image(nsImage: icon)
                                    .resizable()
                                    .frame(width: 12, height: 12)
                            }

                            Circle()
                                .fill(app.isProducingAudio ? Color.green : Color.clear)
                                .frame(width: 4, height: 4)

                            Text(app.name)
                                .font(.system(size: 10))
                                .foregroundColor(included ? .primary : .secondary)
                                .lineLimit(1)
                                .frame(width: 72, alignment: .leading)

                            Slider(
                                value: Binding(
                                    get: { Double(lbVol) },
                                    set: { vm.setLoopbackAppVolume(app, volume: Float($0)) }
                                ),
                                in: 0.0...2.0
                            )
                            .controlSize(.mini)
                            .disabled(!included)

                            Button(action: { vm.setLoopbackAppVolume(app, volume: 1.0) }) {
                                Text(included ? "\(Int((lbVol * 100).rounded()))%" : "Off")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundColor(!included ? .secondary : (abs(lbVol - 1.0) > 0.02 ? .accentColor : .secondary))
                                    .frame(width: 34, alignment: .trailing)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if vm.runningApps.count > 5 {
                        Button(action: { showAllLoopbackApps.toggle() }) {
                            HStack {
                                Spacer()
                                Text(showAllLoopbackApps ? "Show Fewer Apps" : "Show All (\(vm.runningApps.count) Apps)")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(.secondary)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.04))
                            .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Divider()

            // 3. Internal Audio WAV Recorder
            HStack(spacing: 8) {
                Button(action: { vm.toggleRecording() }) {
                    HStack(spacing: 5) {
                        Image(systemName: vm.isRecording ? "stop.circle.fill" : "record.circle.fill")
                            .foregroundColor(vm.isRecording ? .red : .accentColor)
                        Text(vm.isRecording ? "Stop (\(formatDuration(vm.recordingSeconds)))" : "Record Internal Audio")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(vm.isRecording ? Color.red.opacity(0.14) : Color.primary.opacity(0.07))
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)

                Spacer()

                if let url = vm.lastRecordingURL, !vm.isRecording {
                    Button(action: { vm.revealLastRecordingInFinder() }) {
                        HStack(spacing: 3) {
                            Image(systemName: "folder")
                            Text("Finder")
                        }
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(Color.primary.opacity(0.06))
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                    .help(url.lastPathComponent)
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.03))
        .cornerRadius(8)
    }

    private func formatDuration(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Output-Stage Per-App Mixer & Routing

    private var perAppRoutingPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            let displayedApps = showAllRunningApps ? Array(vm.runningApps.prefix(12)) : Array(vm.runningApps.prefix(6))
            if displayedApps.isEmpty {
                Text("No active media or communication apps detected.")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(displayedApps) { app in
                        let appVol = vm.appVolume(for: app.bundleId)
                        let muted = vm.isAppMuted(app.bundleId)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if let icon = app.icon {
                                    Image(nsImage: icon)
                                        .resizable()
                                        .frame(width: 15, height: 15)
                                }
                                Circle()
                                    .fill(app.isProducingAudio ? Color.green : Color.clear)
                                    .frame(width: 5, height: 5)
                                Text(app.name)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                Spacer()
                                let isDAW = vm.dawBundleIDs.contains(app.bundleId)
                                Button(action: { vm.toggleDAWBundle(app.bundleId) }) {
                                    Text("DAW")
                                        .font(.system(size: 9, weight: isDAW ? .semibold : .regular))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(isDAW ? Color.accentColor : Color.primary.opacity(0.06))
                                        .foregroundColor(isDAW ? .white : .secondary)
                                        .cornerRadius(3)
                                }
                                .buttonStyle(.plain)
                                Menu {
                                    Button("System Default") {
                                        vm.clearAppRoute(app)
                                    }
                                    Divider()
                                    ForEach(vm.devices.filter { $0.hasOutput }) { dev in
                                        Button(dev.name) {
                                            vm.routeApp(app, toDevice: dev)
                                        }
                                    }
                                } label: {
                                    Text(appRouteLabel(for: app.bundleId))
                                        .font(.system(size: 10))
                                        .foregroundColor(vm.appMixerStates[app.bundleId]?.targetDeviceUID != nil ? .accentColor : .secondary)
                                        .frame(width: 105, alignment: .trailing)
                                }
                                .menuStyle(.borderlessButton)
                            }

                            HStack(spacing: 6) {
                                Button(action: { vm.toggleAppMute(app) }) {
                                    Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                        .font(.system(size: 10))
                                        .foregroundColor(muted ? .red : .secondary)
                                        .frame(width: 16)
                                }
                                .buttonStyle(.plain)

                                Slider(
                                    value: Binding(
                                        get: { Double(appVol) },
                                        set: { vm.setAppVolume(app, volume: Float($0)) }
                                    ),
                                    in: 0.0...2.0
                                )
                                .controlSize(.mini)
                                .disabled(muted)

                                Button(action: { vm.setAppVolume(app, volume: 1.0) }) {
                                    Text("\(Int((appVol * 100).rounded()))%")
                                        .font(.system(size: 10).monospacedDigit())
                                        .foregroundColor(abs(appVol - 1.0) > 0.02 ? .accentColor : .secondary)
                                        .frame(width: 34, alignment: .trailing)
                                }
                                .buttonStyle(.plain)
                                .help("Click to reset app volume to 100%")
                            }
                        }
                        .padding(5)
                        .background(Color.primary.opacity(0.03))
                        .cornerRadius(6)
                    }
                }

                if vm.runningApps.count > 6 {
                    Button(action: { showAllRunningApps.toggle() }) {
                        HStack {
                            Spacer()
                            Text(showAllRunningApps ? "Show Less" : "Show All (\(vm.runningApps.count) Apps)")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.04))
                        .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.03))
        .cornerRadius(8)
    }

    private func appRouteLabel(for bundleId: String) -> String {
        guard let uid = vm.appMixerStates[bundleId]?.targetDeviceUID ?? vm.appRoutes[bundleId],
              let dev = vm.devices.first(where: { $0.uid == uid }) else {
            return "System Default"
        }
        return dev.name
    }
}

// MARK: - Reusable Native Control Center Components

struct OutputDeviceRow: View {
    let device: AudioDeviceInfo
    let isSelected: Bool
    @Binding var volume: Float
    var splModeEnabled: Bool = false
    var masterGainDB: Float = -18.0
    var onMasterGainChange: ((Float) -> Void)? = nil
    var onMasterStep: ((Float) -> Void)? = nil
    let onSelect: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                            .frame(width: 26, height: 26)
                        Image(systemName: device.outputSFSymbolName)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(isSelected ? .white : .primary)
                    }

                    VStack(alignment: .leading, spacing: 1) {
                        Text(device.name)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                        Text(device.transportType)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }

                    Spacer()

                    if isSelected {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.accentColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isSelected {
                if splModeEnabled {
                    HStack(spacing: 5) {
                        Text("DAC 100%")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.green)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.14))
                            .cornerRadius(3)
                        Button(action: { onMasterStep?(-0.5) }) {
                            Text("-")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 14, height: 14)
                                .background(Color.primary.opacity(0.08))
                                .cornerRadius(3)
                        }
                        .buttonStyle(.plain)
                        Slider(
                            value: Binding(
                                get: { Double(masterGainDB) },
                                set: { onMasterGainChange?(Float($0)) }
                            ),
                            in: -60.0...0.0,
                            step: 0.5
                        )
                        .controlSize(.mini)
                        Button(action: { onMasterStep?(0.5) }) {
                            Text("+")
                                .font(.system(size: 10, weight: .semibold))
                                .frame(width: 14, height: 14)
                                .background(Color.primary.opacity(0.08))
                                .cornerRadius(3)
                        }
                        .buttonStyle(.plain)
                        Text(String(format: "%+.1f dB", masterGainDB))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 50, alignment: .trailing)
                    }
                    .padding(.bottom, 2)
                } else {
                    HStack(spacing: 8) {
                        Image(systemName: volume < 0.01 ? "speaker.slash.fill" : (volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.3.fill"))
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .frame(width: 26)
                        Slider(
                            value: Binding(
                                get: { Double(volume) },
                                set: { volume = Float($0) }
                            ),
                            in: 0.0...1.0
                        )
                        .controlSize(.mini)
                        Text("\(Int((volume * 100).rounded()))%")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 32, alignment: .trailing)
                    }
                    .padding(.bottom, 2)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

struct DeviceRowButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(isSelected ? Color.accentColor : Color.primary.opacity(0.08))
                        .frame(width: 26, height: 26)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(isSelected ? .white : .primary)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                Spacer()

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isHovered ? Color.primary.opacity(0.07) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

struct DSPSliderRow: View {
    let label: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .frame(width: 108, alignment: .leading)
            Slider(value: $value, in: range)
                .controlSize(.mini)
            Text(valueText)
                .font(.system(size: 10).monospacedDigit())
                .foregroundColor(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }
}

struct SectionDisclosureRow: View {
    let icon: String
    let title: String
    let badge: String
    @Binding var isExpanded: Bool
    var resetTitle: String? = nil
    var resetEnabled: Bool = false
    var onReset: (() -> Void)? = nil
    @State private var isHovered: Bool = false

    private var showResetButton: Bool {
        (isExpanded || resetEnabled) && resetTitle != nil && onReset != nil
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isExpanded.toggle()
                }
            }) {
                HStack(spacing: 8) {
                    Image(systemName: icon)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .frame(width: 16)
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Spacer()
                    if !showResetButton {
                        Text(badge)
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if showResetButton, let resetTitle, let onReset {
                Button(action: onReset) {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 9, weight: .semibold))
                        Text(resetTitle)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .foregroundColor(resetEnabled ? .accentColor : .secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(resetEnabled ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.05))
                    .cornerRadius(4)
                }
                .buttonStyle(.plain)
                .disabled(!resetEnabled)
                .fixedSize()
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(isHovered ? Color.primary.opacity(0.06) : Color.clear)
        )
        .onHover { hovering in
            isHovered = hovering
        }
    }
}
