import SwiftUI
import AppKit
import AudioMatrixCore

@MainActor
public final class CalibrationWizardWindowController: NSObject, NSWindowDelegate {
    public static let shared = CalibrationWizardWindowController()

    private var window: NSWindow?
    private weak var boundVM: AudioMatrixViewModel?

    private override init() {
        super.init()
    }

    public func open(vm: AudioMatrixViewModel) {
        boundVM = vm
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = CalibrationWizardView(vm: vm) { [weak self] in
            self?.close()
        }
        let hosting = NSHostingController(rootView: contentView)

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 356, height: 340),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "SPL Calibration"
        win.level = .floating
        win.isReleasedWhenClosed = false
        win.contentViewController = hosting
        win.delegate = self
        win.center()
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = win
    }

    public func close() {
        boundVM?.stopCalibrationPinkNoise()
        window?.orderOut(nil)
    }

    public func windowWillClose(_ notification: Notification) {
        boundVM?.stopCalibrationPinkNoise()
    }
}

struct CalibrationWizardView: View {
    @ObservedObject var vm: AudioMatrixViewModel
    let onClose: () -> Void

    @State private var mode: CalibrationMode = .exact
    @State private var refDBAText: String = "70.0"

    private var parsedRefDBA: Double {
        max(45.0, min(95.0, Double(refDBAText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 70.0))
    }

    private var previewInferredSPLMax: Double {
        let ref = (mode == .exact) ? parsedRefDBA : 68.0
        return BuiltInDSPEngine.inferSPLMaxFromCalibration(
            refSPLdBA: ref,
            pinkAdBFS: Double(vm.telemetry.pinkNoiseAdBFS),
            masterGainDB: vm.splConfig.masterGainDB
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(vm.currentDAC().name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(vm.currentHeadphone().displayName)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let active = vm.activeCalibrationEntry() {
                    HStack(spacing: 4) {
                        Text(String(format: "%@ %+.1f dB", active.mode.badgeLabel, active.offsetDB))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundColor(.green)
                        Button("Clear") {
                            vm.clearActiveCalibration()
                        }
                        .font(.system(size: 10))
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.green.opacity(0.12))
                    .cornerRadius(5)
                }
            }

            Picker("", selection: $mode) {
                Text("Meter / AirPods Ref").tag(CalibrationMode.exact)
                Text("Quick 68 dBA Anchor").tag(CalibrationMode.estimated)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            if vm.currentDAC().hasPhysicalKnob {
                Text("Keep your physical DAC knob fixed at your preferred listening mark before calibrating.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            // Pink Noise Playback + Master dB Fader
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(action: {
                        if vm.isCalibrationPinkNoiseActive {
                            vm.stopCalibrationPinkNoise()
                        } else {
                            vm.startCalibrationPinkNoise()
                        }
                    }) {
                        HStack(spacing: 5) {
                            Image(systemName: vm.isCalibrationPinkNoiseActive ? "stop.fill" : "play.fill")
                                .font(.system(size: 10))
                            Text(vm.isCalibrationPinkNoiseActive ? "Stop Pink Noise" : "Play -14 dBFS Pink Noise")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(vm.isCalibrationPinkNoiseActive ? Color.red : Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(6)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Text(String(format: "Live %.1f dBA", max(0.0, vm.telemetry.shortTermDBA)))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundColor(.secondary)
                }

                HStack(spacing: 6) {
                    Text("Master")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(width: 44, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(vm.splConfig.masterGainDB) },
                            set: { vm.setMasterGainDB(Float($0)) }
                        ),
                        in: -60.0...0.0,
                        step: 0.5
                    )
                    .controlSize(.small)
                    Text(String(format: "%+.1f dB", vm.splConfig.masterGainDB))
                        .font(.system(size: 11).monospacedDigit())
                        .frame(width: 54, alignment: .trailing)
                }
            }
            .padding(10)
            .background(Color.primary.opacity(0.04))
            .cornerRadius(8)

            if mode == .exact {
                HStack(spacing: 8) {
                    Text("Reference Meter (dBA)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    TextField("70.0", text: $refDBAText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11).monospacedDigit())
                        .frame(width: 68)
                }
                Text("Match perceived loudness to your AirPods + Hearing meter or SPL meter, enter that dBA value, and save.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            } else {
                Text("Adjust the slider until pink noise sounds like relaxed conversational speech, then anchor as 68 dBA.")
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
            }

            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text(String(format: "Inferred SPLmax: %.1f dB", previewInferredSPLMax))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    let delta = previewInferredSPLMax - vm.baseSPLMaxDB()
                    Text(String(format: "Chain Offset: %+.1f dB", delta))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("Close") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Button(mode == .exact ? "Save Exact" : "Anchor 68 dBA") {
                    let ref = (mode == .exact) ? parsedRefDBA : 68.0
                    vm.saveCalibration(refSPLdBA: ref, mode: mode)
                    onClose()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .onDisappear {
            vm.stopCalibrationPinkNoise()
        }
    }
}
