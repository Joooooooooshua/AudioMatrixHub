import Foundation
import os.lock
import CAudioMatrixRust

/// Swift wrapper around the zero-allocation cross-platform Rust DSP, ISO 226 Loudness,
/// Lookahead Brickwall SPL Limiter & IEC 61672 A-Weighting Meter (`libaudiomatrix_rust_core.a`).
public final class BuiltInDSPEngine {
    public static var rustCoreVersion: String {
        String(cString: am_core_version())
    }

    public static var platformBackendName: String {
        String(cString: am_platform_backend_name())
    }

    public static func vMaxFromPower(watts: Double, loadOhms: Double) -> Double {
        am_spl_vmax_from_power(watts, loadOhms)
    }

    public static func computeSPLMax(dac: DACProfile, headphone: HeadphoneProfile, chainOffset: Double = 0.0) -> Double {
        headphone.splMax(on: dac, chainOffset: chainOffset)
    }

    public static func inferSPLMaxFromCalibration(refSPLdBA: Double, pinkAdBFS: Double, masterGainDB: Float) -> Double {
        am_spl_infer_max_from_calibration(refSPLdBA, pinkAdBFS, Double(masterGainDB))
    }

    public static func equalSPLMasterGain(oldMasterDB: Float, oldSPLMax: Double, newSPLMax: Double) -> Float {
        if newSPLMax <= oldSPLMax {
            return Float(max(-60.0, min(0.0, Double(oldMasterDB))))
        }
        let raw = Double(oldMasterDB) - (newSPLMax - oldSPLMax)
        let quantized = floor(raw * 2.0) * 0.5
        return Float(max(-60.0, min(0.0, quantized)))
    }

    private var paramLock = os_unfair_lock_s()
    private var telemetryLock = os_unfair_lock_s()
    private var targetSettings: BuiltInDSPSettings
    private var targetSPLConfig = SPLReferenceConfig()
    private var targetSPLMaxDB: Double = 111.78
    private var pendingDosePercent: Double? = nil
    private var pendingPinkNoise: (enabled: Bool, targetDBFS: Float)? = nil
    private var pendingReset: Bool = false
    private var cachedTelemetry = AmSplTelemetry()

    public private(set) var sampleRate: Double
    private let rustEngine: OpaquePointer

    public init(sampleRate: Double = 48000.0, settings: BuiltInDSPSettings = BuiltInDSPSettings()) {
        let clamped = max(8000.0, sampleRate)
        self.sampleRate = clamped
        self.targetSettings = settings
        guard let ptr = am_dsp_create(clamped) else {
            fatalError("Failed to allocate Rust AmDspEngine")
        }
        self.rustEngine = ptr
        am_dsp_configure(
            ptr,
            clamped,
            settings.isEnabled,
            settings.crossfeedAmount,
            settings.roomAmbience,
            settings.bassTiltDB,
            settings.midTiltDB,
            settings.trebleTiltDB,
            settings.safeHeadroomLimiter
        )
    }

    deinit {
        am_dsp_destroy(rustEngine)
    }

    public func updateSettings(_ newSettings: BuiltInDSPSettings) {
        os_unfair_lock_lock(&paramLock)
        targetSettings = newSettings
        os_unfair_lock_unlock(&paramLock)
    }

    public func updateSPLConfig(_ splConfig: SPLReferenceConfig, splMaxDB: Double) {
        os_unfair_lock_lock(&paramLock)
        targetSPLConfig = splConfig
        targetSPLMaxDB = splMaxDB
        os_unfair_lock_unlock(&paramLock)
    }

    public func setHearingDosePercent(_ percent: Double) {
        let clamped = max(0.0, min(999.0, percent))
        os_unfair_lock_lock(&paramLock)
        pendingDosePercent = clamped
        os_unfair_lock_unlock(&paramLock)

        os_unfair_lock_lock(&telemetryLock)
        cachedTelemetry.dose_percent = clamped
        os_unfair_lock_unlock(&telemetryLock)
    }

    public func setPinkNoise(enabled: Bool, targetDBFS: Float = -14.0) {
        os_unfair_lock_lock(&paramLock)
        pendingPinkNoise = (enabled, targetDBFS)
        os_unfair_lock_unlock(&paramLock)
    }

    public func readTelemetry() -> SPLTelemetrySnapshot {
        os_unfair_lock_lock(&telemetryLock)
        let raw = cachedTelemetry
        os_unfair_lock_unlock(&telemetryLock)

        os_unfair_lock_lock(&paramLock)
        let configuredSPLMax = targetSPLMaxDB
        let configuredTargetSPL = configuredSPLMax - 14.0 + Double(targetSPLConfig.masterGainDB)
        os_unfair_lock_unlock(&paramLock)

        let splMax: Float = raw.spl_max_db > 0 ? raw.spl_max_db : Float(configuredSPLMax)
        let targetSPL: Float = raw.spl_max_db > 0 ? raw.target_spl_db : Float(configuredTargetSPL)
        let pinkAdBFS: Float = (raw.pink_noise_a_dbfs <= -1.0 && raw.pink_noise_a_dbfs >= -40.0) ? raw.pink_noise_a_dbfs : -16.2
        return SPLTelemetrySnapshot(
            shortTermDBA: raw.short_term_dba,
            shortTermUnweighted: raw.short_term_unweighted,
            fastPeakDBA: raw.fast_peak_dba,
            fastPeakUnweighted: raw.fast_peak_unweighted,
            limiterGRdB: raw.limiter_gr_db,
            dosePercent: raw.dose_percent,
            splMaxDB: splMax,
            targetSPLDB: targetSPL,
            loudnessBassDB: raw.loudness_bass_db,
            pinkNoiseAdBFS: pinkAdBFS
        )
    }

    public func currentSettings() -> BuiltInDSPSettings {
        os_unfair_lock_lock(&paramLock)
        let copy = targetSettings
        os_unfair_lock_unlock(&paramLock)
        return copy
    }

    public func setSampleRate(_ newRate: Double) {
        let clamped = max(8000.0, newRate)
        os_unfair_lock_lock(&paramLock)
        sampleRate = clamped
        os_unfair_lock_unlock(&paramLock)
    }

    public func resetState() {
        os_unfair_lock_lock(&paramLock)
        pendingReset = true
        os_unfair_lock_unlock(&paramLock)
    }

    public func processStereoInterleaved(_ buffer: UnsafeMutableBufferPointer<Float>, frameCount: Int) {
        guard let base = buffer.baseAddress, buffer.count >= frameCount * 2 else { return }
        processDualBusStereoInterleaved(casual: base, dawDirect: nil, frameCount: frameCount)
    }

    public func processDualBusStereoInterleaved(
        casual: UnsafeMutablePointer<Float>,
        dawDirect: UnsafePointer<Float>?,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }

        if os_unfair_lock_trylock(&paramLock) {
            let target = targetSettings
            let spl = targetSPLConfig
            let splMax = targetSPLMaxDB
            let sr = sampleRate
            let shouldReset = pendingReset
            pendingReset = false
            let initialDose = pendingDosePercent
            pendingDosePercent = nil
            let pinkUpdate = pendingPinkNoise
            pendingPinkNoise = nil
            os_unfair_lock_unlock(&paramLock)

            if shouldReset {
                am_dsp_reset(rustEngine)
            }
            if let dose = initialDose {
                am_dsp_set_dose_percent(rustEngine, dose)
            }
            if let pink = pinkUpdate {
                am_dsp_set_pink_noise(rustEngine, pink.enabled, pink.targetDBFS)
            }
            am_dsp_configure(
                rustEngine,
                sr,
                target.isEnabled,
                target.crossfeedAmount,
                target.roomAmbience,
                target.bassTiltDB,
                target.midTiltDB,
                target.trebleTiltDB,
                target.safeHeadroomLimiter
            )
            am_dsp_configure_spl(
                rustEngine,
                spl.enabled,
                spl.mixingBypass,
                splMax,
                spl.masterGainDB,
                spl.ceilingDB,
                spl.loudnessEnabled,
                spl.loudnessStrength,
                spl.refSPLdB,
                spl.casualAGCEnabled
            )
        }

        am_dsp_process_dual_bus(
            rustEngine,
            casual,
            dawDirect,
            dawDirect != nil,
            frameCount
        )

        var snap = AmSplTelemetry()
        am_dsp_get_telemetry(rustEngine, &snap)
        if os_unfair_lock_trylock(&telemetryLock) {
            cachedTelemetry = snap
            os_unfair_lock_unlock(&telemetryLock)
        }
    }
}
