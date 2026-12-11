pub mod backend;
pub mod dsp;
pub mod osc;
pub mod ring_buffer;
pub mod spl;
pub mod wav;

pub use backend::{
    am_core_version, am_platform_backend_name, AppAudioStream, AudioPlatformBackend, BackendKind,
    DspConfigState, DspPresetSpeaker, DspPresetTone, LoopbackMixChannel, NativePlatformBackend,
    PlatformAudioDevice, SystemAudioController,
};
pub use dsp::{
    am_dsp_configure, am_dsp_configure_spl, am_dsp_create, am_dsp_destroy, am_dsp_get_telemetry,
    am_dsp_process_dual_bus, am_dsp_process_stereo_interleaved, am_dsp_reset,
    am_dsp_set_dose_percent, am_dsp_set_pink_noise, AmDspEngine,
};
pub use osc::{
    am_osc_slugify, decode_float_message, encode_float_message, encode_osc_string, slugify_str,
};
pub use ring_buffer::{
    am_ring_available_frames, am_ring_create, am_ring_destroy, am_ring_read, am_ring_reset,
    am_ring_trim_to, am_ring_write, AmRingBuffer,
};
pub use spl::{
    am_gear_embedded_dacs_json, am_gear_embedded_headphones_json, am_spl_compute_max,
    am_spl_infer_max_from_calibration, am_spl_vmax_from_power, compute_loudness_biquad_gains,
    compute_spl_max, default_dac_presets, default_headphone_presets, equal_spl_master_gain,
    fuzzy_search_headphones, infer_spl_max_from_calibration, iso226_compensation_db, iso226_spl,
    load_embedded_dacs, load_embedded_headphones, match_dac_for_device, match_dac_name,
    vmax_from_power, AWeightingFilter, AmSplTelemetry, CalibrationEntry, CalibrationMode,
    DacMatchRule, DacProfile, HeadphoneProfile, HeadphoneType, ImpedanceVoltageTier,
    LookaheadBrickwallLimiter, PinkNoiseGenerator, SensitivityUnit, SlowCasualAgc, SplMeter,
};
pub use wav::am_wav_write_header;
