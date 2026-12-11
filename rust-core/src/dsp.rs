use std::f32::consts::PI;

use crate::spl::{
    compute_loudness_biquad_gains, AmSplTelemetry, LookaheadBrickwallLimiter, PinkNoiseGenerator,
    SlowCasualAgc, SplMeter,
};

const ITD_BUFFER_SIZE: usize = 256;
const ITD_BUFFER_MASK: usize = 255;
const ROOM_BUFFER_SIZE: usize = 8192;
const ROOM_BUFFER_MASK: usize = 8191;
const MAX_SCRATCH_SAMPLES: usize = 16_384;

#[derive(Clone, Copy)]
struct BiquadCoeffs {
    b0: f32,
    b1: f32,
    b2: f32,
    a1: f32,
    a2: f32,
}

impl Default for BiquadCoeffs {
    fn default() -> Self {
        Self {
            b0: 1.0,
            b1: 0.0,
            b2: 0.0,
            a1: 0.0,
            a2: 0.0,
        }
    }
}

#[derive(Default, Clone, Copy)]
struct BiquadState {
    z1_l: f32,
    z2_l: f32,
    z1_r: f32,
    z2_r: f32,
}

impl BiquadState {
    fn reset(&mut self) {
        self.z1_l = 0.0;
        self.z2_l = 0.0;
        self.z1_r = 0.0;
        self.z2_r = 0.0;
    }

    #[inline(always)]
    fn process_stereo(&mut self, left: &mut f32, right: &mut f32, c: &BiquadCoeffs) {
        let out_l = c.b0 * *left + self.z1_l;
        self.z1_l = c.b1 * *left - c.a1 * out_l + self.z2_l;
        self.z2_l = c.b2 * *left - c.a2 * out_l;
        *left = out_l;

        let out_r = c.b0 * *right + self.z1_r;
        self.z1_r = c.b1 * *right - c.a1 * out_r + self.z2_r;
        self.z2_r = c.b2 * *right - c.a2 * out_r;
        *right = out_r;
    }
}

/// Zero-allocation real-time dual-bus stereo DSP, ISO 226 loudness, lookahead limiter & SPL monitor.
pub struct AmDspEngine {
    sample_rate: f64,
    target_enabled: bool,
    target_crossfeed: f32,
    target_room: f32,
    target_bass_db: f32,
    target_mid_db: f32,
    target_treble_db: f32,
    target_limiter_enabled: bool,

    // SPL-calibrated chain parameters
    spl_mode_enabled: bool,
    mixing_bypass: bool,
    spl_max_db: f64,
    master_gain_db: f32,
    spl_ceiling_db: f64,
    loudness_enabled: bool,
    loudness_strength: f32,
    ref_spl_db: f64,
    casual_agc_enabled: bool,
    initialized_spl: bool,

    cur_crossfeed: f32,
    cur_room: f32,
    cur_bass_db: f32,
    cur_mid_db: f32,
    cur_treble_db: f32,
    cur_active_blend: f32,
    cur_master_linear: f32,
    cur_loud_sub_db: f32,
    cur_loud_bass_db: f32,
    cur_loud_treble_db: f32,
    initialized_params: bool,

    last_bass_db: f32,
    last_mid_db: f32,
    last_treble_db: f32,
    last_loud_sub_db: f32,
    last_loud_bass_db: f32,
    last_loud_treble_db: f32,
    last_sample_rate: f64,

    itd_delay_l: Vec<f32>,
    itd_delay_r: Vec<f32>,
    itd_write_idx: usize,

    room_delay_l: Vec<f32>,
    room_delay_r: Vec<f32>,
    room_write_idx: usize,

    shadow_lp_l: f32,
    shadow_lp_r: f32,
    bass_comp_lp_l: f32,
    bass_comp_lp_r: f32,
    room_damp_l: f32,
    room_damp_r: f32,

    // Tone EQ filters
    low_shelf_coeffs: BiquadCoeffs,
    low_shelf_state: BiquadState,
    mid_bell_coeffs: BiquadCoeffs,
    mid_bell_state: BiquadState,
    high_shelf_coeffs: BiquadCoeffs,
    high_shelf_state: BiquadState,

    // ISO 226:2003 Dynamic Loudness filters
    loud_sub_coeffs: BiquadCoeffs,
    loud_sub_state: BiquadState,
    loud_bass_coeffs: BiquadCoeffs,
    loud_bass_state: BiquadState,
    loud_treble_coeffs: BiquadCoeffs,
    loud_treble_state: BiquadState,

    limiter_env: f32,
    lookahead_limiter: LookaheadBrickwallLimiter,
    casual_agc: SlowCasualAgc,
    pink_gen: PinkNoiseGenerator,
    spl_meter: SplMeter,
    last_telemetry: AmSplTelemetry,
    dry_scratch: Vec<f32>,
}

impl AmDspEngine {
    pub fn new(sample_rate: f64) -> Self {
        let clamped_sr = sample_rate.max(8_000.0);
        let mut engine = Self {
            sample_rate: clamped_sr,
            target_enabled: false,
            target_crossfeed: 0.0,
            target_room: 0.0,
            target_bass_db: 0.0,
            target_mid_db: 0.0,
            target_treble_db: 0.0,
            target_limiter_enabled: true,
            spl_mode_enabled: false,
            mixing_bypass: false,
            spl_max_db: 111.78,
            master_gain_db: -18.0,
            spl_ceiling_db: 90.0,
            loudness_enabled: true,
            loudness_strength: 0.65,
            ref_spl_db: 80.0,
            casual_agc_enabled: false,
            initialized_spl: false,
            cur_crossfeed: 0.0,
            cur_room: 0.0,
            cur_bass_db: 0.0,
            cur_mid_db: 0.0,
            cur_treble_db: 0.0,
            cur_active_blend: 0.0,
            cur_master_linear: 1.0,
            cur_loud_sub_db: 0.0,
            cur_loud_bass_db: 0.0,
            cur_loud_treble_db: 0.0,
            initialized_params: false,
            last_bass_db: -999.0,
            last_mid_db: -999.0,
            last_treble_db: -999.0,
            last_loud_sub_db: -999.0,
            last_loud_bass_db: -999.0,
            last_loud_treble_db: -999.0,
            last_sample_rate: -1.0,
            itd_delay_l: vec![0.0; ITD_BUFFER_SIZE],
            itd_delay_r: vec![0.0; ITD_BUFFER_SIZE],
            itd_write_idx: 0,
            room_delay_l: vec![0.0; ROOM_BUFFER_SIZE],
            room_delay_r: vec![0.0; ROOM_BUFFER_SIZE],
            room_write_idx: 0,
            shadow_lp_l: 0.0,
            shadow_lp_r: 0.0,
            bass_comp_lp_l: 0.0,
            bass_comp_lp_r: 0.0,
            room_damp_l: 0.0,
            room_damp_r: 0.0,
            low_shelf_coeffs: BiquadCoeffs::default(),
            low_shelf_state: BiquadState::default(),
            mid_bell_coeffs: BiquadCoeffs::default(),
            mid_bell_state: BiquadState::default(),
            high_shelf_coeffs: BiquadCoeffs::default(),
            high_shelf_state: BiquadState::default(),
            loud_sub_coeffs: BiquadCoeffs::default(),
            loud_sub_state: BiquadState::default(),
            loud_bass_coeffs: BiquadCoeffs::default(),
            loud_bass_state: BiquadState::default(),
            loud_treble_coeffs: BiquadCoeffs::default(),
            loud_treble_state: BiquadState::default(),
            limiter_env: 0.0,
            lookahead_limiter: LookaheadBrickwallLimiter::new(clamped_sr),
            casual_agc: SlowCasualAgc::new(clamped_sr),
            pink_gen: PinkNoiseGenerator::new(clamped_sr),
            spl_meter: SplMeter::new(clamped_sr),
            last_telemetry: AmSplTelemetry::default(),
            dry_scratch: vec![0.0; MAX_SCRATCH_SAMPLES],
        };
        engine.last_telemetry.pink_noise_a_dbfs = -16.2;
        engine.recompute_all_biquads_if_needed(true, clamped_sr);
        engine
    }

    pub fn reset(&mut self) {
        self.itd_delay_l.fill(0.0);
        self.itd_delay_r.fill(0.0);
        self.room_delay_l.fill(0.0);
        self.room_delay_r.fill(0.0);
        self.itd_write_idx = 0;
        self.room_write_idx = 0;
        self.shadow_lp_l = 0.0;
        self.shadow_lp_r = 0.0;
        self.bass_comp_lp_l = 0.0;
        self.bass_comp_lp_r = 0.0;
        self.room_damp_l = 0.0;
        self.room_damp_r = 0.0;
        self.low_shelf_state.reset();
        self.mid_bell_state.reset();
        self.high_shelf_state.reset();
        self.loud_sub_state.reset();
        self.loud_bass_state.reset();
        self.loud_treble_state.reset();
        self.limiter_env = 0.0;
        self.lookahead_limiter.reset();
        self.casual_agc.reset();
        self.spl_meter.reset();
    }

    pub fn set_pink_noise(&mut self, enabled: bool, target_dbfs_aes17: f32) {
        self.pink_gen.set_enabled(enabled, target_dbfs_aes17);
    }

    #[allow(clippy::too_many_arguments)]
    pub fn configure(
        &mut self,
        sample_rate: f64,
        enabled: bool,
        crossfeed: f32,
        room: f32,
        bass_db: f32,
        mid_db: f32,
        treble_db: f32,
        limiter_enabled: bool,
    ) {
        self.sample_rate = sample_rate.max(8_000.0);
        self.lookahead_limiter.set_sample_rate(self.sample_rate);
        self.spl_meter.set_sample_rate(self.sample_rate);
        self.pink_gen.set_sample_rate(self.sample_rate);
        self.target_enabled = enabled;
        self.target_crossfeed = crossfeed.clamp(0.0, 1.0);
        self.target_room = room.clamp(0.0, 1.0);
        self.target_bass_db = bass_db.clamp(-12.0, 12.0);
        self.target_mid_db = mid_db.clamp(-12.0, 12.0);
        self.target_treble_db = treble_db.clamp(-12.0, 12.0);
        self.target_limiter_enabled = limiter_enabled;

        if !self.initialized_params {
            self.cur_crossfeed = self.target_crossfeed;
            self.cur_room = self.target_room;
            self.cur_bass_db = self.target_bass_db;
            self.cur_mid_db = self.target_mid_db;
            self.cur_treble_db = self.target_treble_db;
            self.cur_active_blend = if enabled { 1.0 } else { 0.0 };
            self.initialized_params = true;
            self.recompute_all_biquads_if_needed(true, self.sample_rate);
        }
    }

    #[allow(clippy::too_many_arguments)]
    pub fn configure_spl(
        &mut self,
        spl_mode_enabled: bool,
        mixing_bypass: bool,
        spl_max_db: f64,
        master_gain_db: f32,
        spl_ceiling_db: f64,
        loudness_enabled: bool,
        loudness_strength: f32,
        ref_spl_db: f64,
        casual_agc_enabled: bool,
    ) {
        self.spl_mode_enabled = spl_mode_enabled;
        self.mixing_bypass = mixing_bypass;
        self.spl_max_db = spl_max_db.clamp(60.0, 160.0);
        self.master_gain_db = master_gain_db.clamp(-60.0, 0.0);
        self.spl_ceiling_db = spl_ceiling_db.clamp(70.0, 120.0);
        self.loudness_enabled = loudness_enabled;
        self.loudness_strength = loudness_strength.clamp(0.0, 1.0);
        self.ref_spl_db = ref_spl_db.clamp(65.0, 95.0);
        self.casual_agc_enabled = casual_agc_enabled;

        if !self.initialized_spl {
            self.cur_master_linear = 10.0f32.powf(self.master_gain_db / 20.0);
            let (ls, lb, lt) = self.target_loudness_gains();
            self.cur_loud_sub_db = ls;
            self.cur_loud_bass_db = lb;
            self.cur_loud_treble_db = lt;
            self.initialized_spl = true;
            self.recompute_loudness_biquads(true, self.sample_rate);
        }
    }

    pub fn set_dose_percent(&mut self, percent: f64) {
        self.spl_meter.dose_percent = percent.clamp(0.0, 999.0);
        self.last_telemetry.dose_percent = self.spl_meter.dose_percent;
    }

    pub fn telemetry(&self) -> AmSplTelemetry {
        self.last_telemetry
    }

    fn target_loudness_gains(&self) -> (f32, f32, f32) {
        if !self.spl_mode_enabled || !self.loudness_enabled || self.mixing_bypass {
            return (0.0, 0.0, 0.0);
        }
        compute_loudness_biquad_gains(
            self.spl_max_db,
            self.master_gain_db as f64,
            self.ref_spl_db,
            self.loudness_strength,
        )
    }

    pub fn process_stereo_interleaved(&mut self, samples: &mut [f32], frame_count: usize) {
        self.process_dual_bus(samples, None, frame_count);
    }

    /// Dual-bus audio processing chain:
    /// 1. Casual Bus: Optional Slow AGC -> ISO 226 Loudness -> Built-in Spatial/Tone DSP (`!mixing_bypass`)
    /// 2. DAW Direct Bus: summed untouched after all Casual EQ/AGC/Spatial stages
    /// 3. Shared 32-bit float Master Volume (dB steps)
    /// 4. Brickwall Lookahead SPL Limiter (`spl_ceiling_db - spl_max_db`)
    /// 5. IEC 61672 A-Weighting + AES17 RMS SPL & WHO Dose telemetry
    pub fn process_dual_bus(
        &mut self,
        casual: &mut [f32],
        daw_direct: Option<&[f32]>,
        frame_count: usize,
    ) {
        let total_samples = frame_count.saturating_mul(2);
        if frame_count == 0 || casual.len() < total_samples {
            return;
        }

        let rate = self.sample_rate;
        let sr = rate as f32;
        if (rate - self.last_sample_rate).abs() > 1.0 {
            self.recompute_all_biquads_if_needed(true, rate);
            self.recompute_loudness_biquads(true, rate);
        }

        // Clean NaN/Inf on Casual input first
        for s in &mut casual[..total_samples] {
            if !s.is_finite() {
                *s = 0.0;
            }
        }

        if self.pink_gen.is_active() {
            // Reference Pink Noise mode: bypass Casual/DAW content & EQ; feed calibrated pink signal -> Master dB -> Limiter -> SPL Meter
            self.pink_gen.process_stereo_interleaved(casual, frame_count);
        } else {
            // Stage 1: Casual-only processing (bypassed strictly when Mixing Bypass is engaged)
            if !self.mixing_bypass {
                if self.casual_agc_enabled && self.spl_mode_enabled {
                    self.casual_agc.process_stereo_interleaved(casual, frame_count);
                }

                if self.spl_mode_enabled {
                    let (tgt_ls, tgt_lb, tgt_lt) = self.target_loudness_gains();
                    if tgt_ls.abs() > 0.01
                        || tgt_lb.abs() > 0.01
                        || tgt_lt.abs() > 0.01
                        || self.cur_loud_sub_db.abs() > 0.01
                        || self.cur_loud_bass_db.abs() > 0.01
                        || self.cur_loud_treble_db.abs() > 0.01
                    {
                        for f in 0..frame_count {
                            if (f & 63) == 0 {
                                self.cur_loud_sub_db += (tgt_ls - self.cur_loud_sub_db) * 0.25;
                                self.cur_loud_bass_db += (tgt_lb - self.cur_loud_bass_db) * 0.25;
                                self.cur_loud_treble_db += (tgt_lt - self.cur_loud_treble_db) * 0.25;
                                self.recompute_loudness_biquads(false, rate);
                            }
                            let idx = f * 2;
                            let mut l = casual[idx];
                            let mut r = casual[idx + 1];
                            self.loud_sub_state
                                .process_stereo(&mut l, &mut r, &self.loud_sub_coeffs);
                            self.loud_bass_state
                                .process_stereo(&mut l, &mut r, &self.loud_bass_coeffs);
                            self.loud_treble_state
                                .process_stereo(&mut l, &mut r, &self.loud_treble_coeffs);
                            casual[idx] = l;
                            casual[idx + 1] = r;
                        }
                    }
                }

                self.run_spatial_and_tone_stage(casual, frame_count, rate, sr);
            }

            // Stage 2: Sum DAW Direct Bus (untouched by AGC, ISO 226, Speaker Sim, or Tone EQ)
            if let Some(daw) = daw_direct {
                if daw.len() >= total_samples {
                    for i in 0..total_samples {
                        let d = daw[i];
                        if d.is_finite() {
                            casual[i] += d;
                        }
                    }
                }
            }
        }

        // Stage 3 & 4: Exact 32-bit float dB Master Volume -> Lookahead Brickwall SPL Limiter
        if self.spl_mode_enabled {
            let target_linear = if self.master_gain_db <= -59.9 {
                0.0
            } else {
                10.0f32.powf(self.master_gain_db / 20.0)
            };
            let smooth = 0.992f32;
            let smooth1 = 1.0 - smooth;
            for f in 0..frame_count {
                self.cur_master_linear = self.cur_master_linear * smooth + target_linear * smooth1;
                let idx = f * 2;
                casual[idx] *= self.cur_master_linear;
                casual[idx + 1] *= self.cur_master_linear;
            }

            let t_dbfs = self.spl_ceiling_db - self.spl_max_db;
            let thresh_linear = 10.0f64.powf(t_dbfs / 20.0).min(0.98855) as f32;
            self.lookahead_limiter
                .process_stereo_interleaved(casual, frame_count, thresh_linear);
        } else {
            // Standard mode soft-knee safety limiter
            if self.target_limiter_enabled && self.target_enabled {
                let attack_coeff = (-1.0 / (0.0005 * sr)).exp();
                let release_coeff = (-1.0 / (0.080 * sr)).exp();
                let limiter_threshold = 0.89125f32;
                for f in 0..frame_count {
                    let idx = f * 2;
                    let mut out_l = casual[idx];
                    let mut out_r = casual[idx + 1];
                    let peak = out_l.abs().max(out_r.abs());
                    if peak > self.limiter_env {
                        self.limiter_env =
                            attack_coeff * self.limiter_env + (1.0 - attack_coeff) * peak;
                    } else {
                        self.limiter_env =
                            release_coeff * self.limiter_env + (1.0 - release_coeff) * peak;
                    }
                    if self.limiter_env > limiter_threshold {
                        let gr = limiter_threshold / self.limiter_env;
                        out_l *= gr;
                        out_r *= gr;
                    }
                    out_l = (out_l * 1.03).tanh() * 0.966;
                    out_r = (out_r * 1.03).tanh() * 0.966;
                    casual[idx] = if out_l.is_finite() {
                        out_l.clamp(-1.0, 1.0)
                    } else {
                        0.0
                    };
                    casual[idx + 1] = if out_r.is_finite() {
                        out_r.clamp(-1.0, 1.0)
                    } else {
                        0.0
                    };
                }
            } else {
                for s in &mut casual[..total_samples] {
                    *s = if s.is_finite() {
                        s.clamp(-1.0, 1.0)
                    } else {
                        0.0
                    };
                }
            }
        }

        // Stage 5: Parallel Post-Limiter IEC 61672 A-Weighting + AES17 SPL & WHO Dose Monitor
        let target_spl = (self.spl_max_db - 14.0 + self.master_gain_db as f64) as f32;
        let gr_db = if self.spl_mode_enabled {
            self.lookahead_limiter.last_gr_db
        } else {
            0.0
        };
        self.last_telemetry = self.spl_meter.process_block(
            casual,
            frame_count,
            self.spl_max_db,
            gr_db,
            target_spl,
        );
        self.last_telemetry.loudness_bass_db =
            if self.spl_mode_enabled && self.loudness_enabled && !self.mixing_bypass {
                self.cur_loud_sub_db.max(self.cur_loud_bass_db).max(0.0)
            } else {
                0.0
            };
        self.last_telemetry.pink_noise_a_dbfs = self.pink_gen.last_a_dbfs as f32;
    }

    fn run_spatial_and_tone_stage(
        &mut self,
        samples: &mut [f32],
        frame_count: usize,
        rate: f64,
        sr: f32,
    ) {
        let total_samples = frame_count * 2;
        let target_blend = if self.target_enabled { 1.0 } else { 0.0 };
        if target_blend == 0.0 && self.cur_active_blend < 0.0001 {
            self.cur_active_blend = 0.0;
            return;
        }

        let use_dry_blend = (self.cur_active_blend < 0.9999 || target_blend < 0.9999)
            && total_samples <= MAX_SCRATCH_SAMPLES;
        if use_dry_blend {
            self.dry_scratch[..total_samples].copy_from_slice(&samples[..total_samples]);
        }

        let itd_samples = ((0.00029 * sr).round() as usize).clamp(1, ITD_BUFFER_SIZE - 2);
        let shadow_alpha = 1.0 - (-2.0 * PI * 1400.0 / sr).exp();
        let bass_comp_alpha = 1.0 - (-2.0 * PI * 300.0 / sr).exp();
        let room_damp_alpha = 1.0 - (-2.0 * PI * 3500.0 / sr).exp();

        let tap1 = ((0.0073 * sr).round() as usize).clamp(1, ROOM_BUFFER_SIZE - 2);
        let tap2 = ((0.0119 * sr).round() as usize).clamp(1, ROOM_BUFFER_SIZE - 2);
        let tap3 = ((0.0171 * sr).round() as usize).clamp(1, ROOM_BUFFER_SIZE - 2);
        let tap4 = ((0.0234 * sr).round() as usize).clamp(1, ROOM_BUFFER_SIZE - 2);

        let smooth_coeff = 0.995f32;
        let smooth_one_minus = 1.0 - smooth_coeff;

        for frame in 0..frame_count {
            if (frame & 63) == 0 {
                self.cur_bass_db += (self.target_bass_db - self.cur_bass_db) * 0.25;
                self.cur_mid_db += (self.target_mid_db - self.cur_mid_db) * 0.25;
                self.cur_treble_db += (self.target_treble_db - self.cur_treble_db) * 0.25;
                self.recompute_all_biquads_if_needed(false, rate);
            }

            self.cur_crossfeed =
                self.cur_crossfeed * smooth_coeff + self.target_crossfeed * smooth_one_minus;
            self.cur_room = self.cur_room * smooth_coeff + self.target_room * smooth_one_minus;
            self.cur_active_blend =
                self.cur_active_blend * smooth_coeff + target_blend * smooth_one_minus;

            let idx = frame * 2;
            let mut in_l = samples[idx];
            let mut in_r = samples[idx + 1];

            self.low_shelf_state
                .process_stereo(&mut in_l, &mut in_r, &self.low_shelf_coeffs);
            self.mid_bell_state
                .process_stereo(&mut in_l, &mut in_r, &self.mid_bell_coeffs);
            self.high_shelf_state
                .process_stereo(&mut in_l, &mut in_r, &self.high_shelf_coeffs);

            self.itd_delay_l[self.itd_write_idx] = in_l;
            self.itd_delay_r[self.itd_write_idx] = in_r;

            let delayed_idx = self.itd_write_idx.wrapping_sub(itd_samples) & ITD_BUFFER_MASK;
            let raw_cross_from_r = self.itd_delay_r[delayed_idx];
            let raw_cross_from_l = self.itd_delay_l[delayed_idx];
            self.itd_write_idx = (self.itd_write_idx + 1) & ITD_BUFFER_MASK;

            self.shadow_lp_l += shadow_alpha * (raw_cross_from_r - self.shadow_lp_l);
            self.shadow_lp_r += shadow_alpha * (raw_cross_from_l - self.shadow_lp_r);
            let shadowed_cross_to_l = self.shadow_lp_l * 0.72 + raw_cross_from_r * 0.14;
            let shadowed_cross_to_r = self.shadow_lp_r * 0.72 + raw_cross_from_l * 0.14;

            self.bass_comp_lp_l += bass_comp_alpha * (in_l - self.bass_comp_lp_l);
            self.bass_comp_lp_r += bass_comp_alpha * (in_r - self.bass_comp_lp_r);

            let cf_gain = self.cur_crossfeed * 0.34;
            let direct_atten = 1.0 - self.cur_crossfeed * 0.16;
            let bass_boost = self.cur_crossfeed * 0.15;

            let stage1_l =
                in_l * direct_atten + self.bass_comp_lp_l * bass_boost + shadowed_cross_to_l * cf_gain;
            let stage1_r =
                in_r * direct_atten + self.bass_comp_lp_r * bass_boost + shadowed_cross_to_r * cf_gain;

            self.room_delay_l[self.room_write_idx] = stage1_l;
            self.room_delay_r[self.room_write_idx] = stage1_r;

            let t1_l = self.room_delay_l[self.room_write_idx.wrapping_sub(tap1) & ROOM_BUFFER_MASK];
            let t1_r = self.room_delay_r[self.room_write_idx.wrapping_sub(tap1) & ROOM_BUFFER_MASK];
            let t2_l = self.room_delay_l[self.room_write_idx.wrapping_sub(tap2) & ROOM_BUFFER_MASK];
            let t2_r = self.room_delay_r[self.room_write_idx.wrapping_sub(tap2) & ROOM_BUFFER_MASK];
            let t3_l = self.room_delay_l[self.room_write_idx.wrapping_sub(tap3) & ROOM_BUFFER_MASK];
            let t3_r = self.room_delay_r[self.room_write_idx.wrapping_sub(tap3) & ROOM_BUFFER_MASK];
            let t4_l = self.room_delay_l[self.room_write_idx.wrapping_sub(tap4) & ROOM_BUFFER_MASK];
            let t4_r = self.room_delay_r[self.room_write_idx.wrapping_sub(tap4) & ROOM_BUFFER_MASK];
            self.room_write_idx = (self.room_write_idx + 1) & ROOM_BUFFER_MASK;

            let raw_refl_l = t1_l * 0.38 + t2_r * 0.28 + t3_l * 0.20 + t4_r * 0.14;
            let raw_refl_r = t1_r * 0.38 + t2_l * 0.28 + t3_r * 0.20 + t4_l * 0.14;

            self.room_damp_l += room_damp_alpha * (raw_refl_l - self.room_damp_l);
            self.room_damp_r += room_damp_alpha * (raw_refl_r - self.room_damp_r);

            let room_gain = self.cur_room * 0.24;
            let mut out_l = stage1_l + self.room_damp_l * room_gain;
            let mut out_r = stage1_r + self.room_damp_r * room_gain;

            if use_dry_blend {
                let d_l = self.dry_scratch[idx];
                let d_r = self.dry_scratch[idx + 1];
                out_l = d_l + (out_l - d_l) * self.cur_active_blend;
                out_r = d_r + (out_r - d_r) * self.cur_active_blend;
            }

            samples[idx] = out_l;
            samples[idx + 1] = out_r;
        }
    }

    fn recompute_all_biquads_if_needed(&mut self, force: bool, rate: f64) {
        let rate_changed = force || (rate - self.last_sample_rate).abs() > 1.0;
        if rate_changed || (self.cur_bass_db - self.last_bass_db).abs() > 0.02 {
            self.low_shelf_coeffs = Self::make_low_shelf(110.0, 0.707, self.cur_bass_db, rate);
            self.last_bass_db = self.cur_bass_db;
        }
        if rate_changed || (self.cur_mid_db - self.last_mid_db).abs() > 0.02 {
            self.mid_bell_coeffs = Self::make_peaking_eq(2500.0, 0.85, self.cur_mid_db, rate);
            self.last_mid_db = self.cur_mid_db;
        }
        if rate_changed || (self.cur_treble_db - self.last_treble_db).abs() > 0.02 {
            self.high_shelf_coeffs =
                Self::make_high_shelf(7000.0, 0.707, self.cur_treble_db, rate);
            self.last_treble_db = self.cur_treble_db;
        }
        self.last_sample_rate = rate;
    }

    fn recompute_loudness_biquads(&mut self, force: bool, rate: f64) {
        if force || (self.cur_loud_sub_db - self.last_loud_sub_db).abs() > 0.02 {
            self.loud_sub_coeffs = Self::make_low_shelf(55.0, 0.65, self.cur_loud_sub_db, rate);
            self.last_loud_sub_db = self.cur_loud_sub_db;
        }
        if force || (self.cur_loud_bass_db - self.last_loud_bass_db).abs() > 0.02 {
            self.loud_bass_coeffs =
                Self::make_peaking_eq(160.0, 0.70, self.cur_loud_bass_db, rate);
            self.last_loud_bass_db = self.cur_loud_bass_db;
        }
        if force || (self.cur_loud_treble_db - self.last_loud_treble_db).abs() > 0.02 {
            self.loud_treble_coeffs =
                Self::make_high_shelf(10000.0, 0.707, self.cur_loud_treble_db, rate);
            self.last_loud_treble_db = self.cur_loud_treble_db;
        }
    }

    fn make_low_shelf(freq: f32, q: f32, gain_db: f32, sample_rate: f64) -> BiquadCoeffs {
        if gain_db.abs() < 0.01 {
            return BiquadCoeffs::default();
        }
        let clamped_db = gain_db.clamp(-14.0, 14.0);
        let a = 10.0f32.powf(clamped_db / 40.0);
        let w0 = 2.0 * PI * freq / (sample_rate as f32);
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);
        let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;

        let a0 = (a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha;
        BiquadCoeffs {
            b0: (a * ((a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha)) / a0,
            b1: (2.0 * a * ((a - 1.0) - (a + 1.0) * cos_w0)) / a0,
            b2: (a * ((a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha)) / a0,
            a1: (-2.0 * ((a - 1.0) + (a + 1.0) * cos_w0)) / a0,
            a2: ((a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha) / a0,
        }
    }

    fn make_high_shelf(freq: f32, q: f32, gain_db: f32, sample_rate: f64) -> BiquadCoeffs {
        if gain_db.abs() < 0.01 {
            return BiquadCoeffs::default();
        }
        let clamped_db = gain_db.clamp(-14.0, 14.0);
        let a = 10.0f32.powf(clamped_db / 40.0);
        let w0 = 2.0 * PI * freq / (sample_rate as f32);
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);
        let two_sqrt_a_alpha = 2.0 * a.sqrt() * alpha;

        let a0 = (a + 1.0) - (a - 1.0) * cos_w0 + two_sqrt_a_alpha;
        BiquadCoeffs {
            b0: (a * ((a + 1.0) + (a - 1.0) * cos_w0 + two_sqrt_a_alpha)) / a0,
            b1: (-2.0 * a * ((a - 1.0) + (a + 1.0) * cos_w0)) / a0,
            b2: (a * ((a + 1.0) + (a - 1.0) * cos_w0 - two_sqrt_a_alpha)) / a0,
            a1: (2.0 * ((a - 1.0) - (a + 1.0) * cos_w0)) / a0,
            a2: ((a + 1.0) - (a - 1.0) * cos_w0 - two_sqrt_a_alpha) / a0,
        }
    }

    fn make_peaking_eq(freq: f32, q: f32, gain_db: f32, sample_rate: f64) -> BiquadCoeffs {
        if gain_db.abs() < 0.01 {
            return BiquadCoeffs::default();
        }
        let clamped_db = gain_db.clamp(-14.0, 14.0);
        let a = 10.0f32.powf(clamped_db / 40.0);
        let w0 = 2.0 * PI * freq / (sample_rate as f32);
        let cos_w0 = w0.cos();
        let sin_w0 = w0.sin();
        let alpha = sin_w0 / (2.0 * q);

        let a0 = 1.0 + alpha / a;
        BiquadCoeffs {
            b0: (1.0 + alpha * a) / a0,
            b1: (-2.0 * cos_w0) / a0,
            b2: (1.0 - alpha * a) / a0,
            a1: (-2.0 * cos_w0) / a0,
            a2: (1.0 - alpha / a) / a0,
        }
    }
}

#[no_mangle]
pub extern "C" fn am_dsp_create(sample_rate: f64) -> *mut AmDspEngine {
    Box::into_raw(Box::new(AmDspEngine::new(sample_rate)))
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_destroy(ptr: *mut AmDspEngine) {
    if !ptr.is_null() {
        drop(Box::from_raw(ptr));
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_reset(ptr: *mut AmDspEngine) {
    if let Some(engine) = ptr.as_mut() {
        engine.reset();
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn am_dsp_configure(
    ptr: *mut AmDspEngine,
    sample_rate: f64,
    enabled: bool,
    crossfeed: f32,
    room: f32,
    bass_db: f32,
    mid_db: f32,
    treble_db: f32,
    limiter_enabled: bool,
) {
    if let Some(engine) = ptr.as_mut() {
        engine.configure(
            sample_rate,
            enabled,
            crossfeed,
            room,
            bass_db,
            mid_db,
            treble_db,
            limiter_enabled,
        );
    }
}

#[no_mangle]
#[allow(clippy::too_many_arguments)]
pub unsafe extern "C" fn am_dsp_configure_spl(
    ptr: *mut AmDspEngine,
    spl_mode_enabled: bool,
    mixing_bypass: bool,
    spl_max_db: f64,
    master_gain_db: f32,
    spl_ceiling_db: f64,
    loudness_enabled: bool,
    loudness_strength: f32,
    ref_spl_db: f64,
    casual_agc_enabled: bool,
) {
    if let Some(engine) = ptr.as_mut() {
        engine.configure_spl(
            spl_mode_enabled,
            mixing_bypass,
            spl_max_db,
            master_gain_db,
            spl_ceiling_db,
            loudness_enabled,
            loudness_strength,
            ref_spl_db,
            casual_agc_enabled,
        );
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_process_stereo_interleaved(
    ptr: *mut AmDspEngine,
    samples: *mut f32,
    frame_count: usize,
) {
    if samples.is_null() || frame_count == 0 {
        return;
    }
    if let Some(engine) = ptr.as_mut() {
        let slice = std::slice::from_raw_parts_mut(samples, frame_count * 2);
        engine.process_stereo_interleaved(slice, frame_count);
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_process_dual_bus(
    ptr: *mut AmDspEngine,
    casual_samples: *mut f32,
    daw_samples: *const f32,
    has_daw: bool,
    frame_count: usize,
) {
    if casual_samples.is_null() || frame_count == 0 {
        return;
    }
    if let Some(engine) = ptr.as_mut() {
        let len = frame_count * 2;
        let casual = std::slice::from_raw_parts_mut(casual_samples, len);
        let daw = if has_daw && !daw_samples.is_null() {
            Some(std::slice::from_raw_parts(daw_samples, len))
        } else {
            None
        };
        engine.process_dual_bus(casual, daw, frame_count);
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_get_telemetry(
    ptr: *const AmDspEngine,
    out_telemetry: *mut AmSplTelemetry,
) {
    if let (Some(engine), Some(out)) = (ptr.as_ref(), out_telemetry.as_mut()) {
        *out = engine.telemetry();
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_set_dose_percent(ptr: *mut AmDspEngine, dose_percent: f64) {
    if let Some(engine) = ptr.as_mut() {
        engine.set_dose_percent(dose_percent);
    }
}

#[no_mangle]
pub unsafe extern "C" fn am_dsp_set_pink_noise(
    ptr: *mut AmDspEngine,
    enabled: bool,
    target_dbfs_aes17: f32,
) {
    if let Some(engine) = ptr.as_mut() {
        engine.set_pink_noise(enabled, target_dbfs_aes17);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_crossfeed_limiter_and_nan_sanitization() {
        unsafe {
            let dsp = am_dsp_create(48_000.0);
            am_dsp_configure(dsp, 48_000.0, true, 0.65, 0.30, 3.0, 0.0, 2.0, true);

            let frame_count = 512usize;
            let mut buf = vec![0.0f32; frame_count * 2];
            buf[0] = 1.0;
            am_dsp_process_stereo_interleaved(dsp, buf.as_mut_ptr(), frame_count);

            let mut right_energy = 0.0f32;
            for f in 1..frame_count {
                let l = buf[f * 2];
                let r = buf[f * 2 + 1];
                assert!(l.is_finite() && r.is_finite());
                right_energy += r * r;
            }
            assert!(right_energy > 1e-4, "crossfeed energy too small: {}", right_energy);

            let mut overload = vec![4.0f32; 256 * 2];
            overload[4] = f32::NAN;
            overload[5] = f32::INFINITY;
            am_dsp_process_stereo_interleaved(dsp, overload.as_mut_ptr(), 256);
            for s in overload {
                assert!(s.is_finite());
                assert!(s.abs() <= 1.0, "limiter overflow: {}", s);
            }

            am_dsp_destroy(dsp);
        }
    }

    #[test]
    fn test_dual_bus_daw_bypass_master_db_and_spl_ceiling() {
        unsafe {
            let dsp = am_dsp_create(48_000.0);
            am_dsp_configure(dsp, 48_000.0, true, 0.0, 0.0, 6.0, 0.0, 0.0, false);
            // Aria 2 SPL_max = 126.97 dB, Ceiling = 90.0 dB => T_dBFS = -36.97 dBFS (~0.01417)
            am_dsp_configure_spl(dsp, true, false, 126.97, 0.0, 90.0, true, 0.65, 80.0, false);

            // Feed loud +6 dBFS signal on DAW Direct bus & silence on Casual bus -> brickwall locks <= T_dBFS
            let frames = 1024;
            let mut casual = vec![0.0f32; frames * 2];
            let daw = vec![2.0f32; frames * 2];
            am_dsp_process_dual_bus(dsp, casual.as_mut_ptr(), daw.as_ptr(), true, frames);

            let expected_thresh = 10.0f32.powf((90.0 - 126.97) / 20.0);
            for s in casual {
                assert!(
                    s.abs() <= expected_thresh + 1e-4,
                    "SPL ceiling violated: {} > {}",
                    s.abs(),
                    expected_thresh
                );
            }

            let mut tel = AmSplTelemetry::default();
            am_dsp_get_telemetry(dsp, &mut tel);
            assert!(tel.limiter_gr_db < -20.0);
            am_dsp_destroy(dsp);
        }
    }
}
