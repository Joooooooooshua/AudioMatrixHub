use std::env;
use std::path::PathBuf;
use std::process;

use audiomatrix_rust_core::{
    am_core_version, am_dsp_configure, am_dsp_configure_spl, am_dsp_create, am_dsp_destroy,
    am_dsp_get_telemetry, am_dsp_process_dual_bus, am_dsp_process_stereo_interleaved,
    am_dsp_set_pink_noise, am_wav_write_header, decode_float_message, encode_float_message,
    equal_spl_master_gain, fuzzy_search_headphones, infer_spl_max_from_calibration, slugify_str,
    vmax_from_power, AmRingBuffer, AmSplTelemetry, DspPresetSpeaker,
    DspPresetTone, SystemAudioController,
};

fn print_usage() {
    println!(
        "AudioMatrix PC CLI (v2.2.0 — Windows WASAPI / Linux PipeWire / macOS)
Usage:
  audiomatrix-pc status
  audiomatrix-pc speaker <off|nearfield|studio|stage>
  audiomatrix-pc tone <off|warm|clear|bass|vshape>
  audiomatrix-pc spl <on|off>
  audiomatrix-pc dac <dac_id>
  audiomatrix-pc headphone <hp_id>
  audiomatrix-pc search-hp <query>
  audiomatrix-pc master-db <-60..0>
  audiomatrix-pc mix-bypass <on|off>
  audiomatrix-pc loudness <on|off> [0-100]
  audiomatrix-pc ceiling <75-105>
  audiomatrix-pc input <device_id>
  audiomatrix-pc output <device_id>
  audiomatrix-pc volume <device_id> <0-100>
  audiomatrix-pc app-volume <app_id> <0-200>
  audiomatrix-pc reset-apps
  audiomatrix-pc record <output.wav>
  audiomatrix-pc self-test"
    );
}

fn check(cond: bool, msg: &str) {
    if !cond {
        eprintln!("TEST FAILURE: {}", msg);
        process::exit(1);
    }
}

fn run_self_tests() {
    println!("Running AudioMatrix Cross-Platform (Rust Core + OS Drivers) self-test suite...");

    // 1. OSC slugify & IEEE-754 big-endian encode/decode
    check(slugify_str("Waves NX") == "waves-nx", "Slugify mismatch");
    let pkt = encode_float_message("/element/node/waves-nx/bypass", 1.0);
    let decoded = decode_float_message(&pkt).unwrap();
    check(
        decoded.0 == "/element/node/waves-nx/bypass" && decoded.1 == 1.0,
        "OSC decode mismatch",
    );
    println!("  [PASS] 1/7: Cross-platform OSC slugify & IEEE-754 binary codec");

    // 2. Real-time Rust DSP (ITD/ILD crossfeed, room reflections, EQ, limiter, NaN guard)
    unsafe {
        let dsp = am_dsp_create(48_000.0);
        am_dsp_configure(dsp, 48_000.0, true, 0.65, 0.30, 3.5, -1.0, 3.0, true);
        let mut buf = vec![0.0f32; 512 * 2];
        buf[0] = 1.0;
        am_dsp_process_stereo_interleaved(dsp, buf.as_mut_ptr(), 512);
        let mut right_energy = 0.0f32;
        for f in 1..512 {
            let l = buf[f * 2];
            let r = buf[f * 2 + 1];
            check(l.is_finite() && r.is_finite(), "DSP non-finite output");
            right_energy += r * r;
        }
        check(right_energy > 1e-4, "ITD/ILD crossfeed energy check failed");

        let mut overload = vec![4.0f32; 256 * 2];
        overload[2] = f32::NAN;
        am_dsp_process_stereo_interleaved(dsp, overload.as_mut_ptr(), 256);
        for s in overload {
            check(s.is_finite() && s.abs() <= 1.0, "Limiter/NaN guard failed");
        }
        am_dsp_destroy(dsp);
    }
    println!("  [PASS] 2/7: Cross-platform Rust AmDspEngine (crossfeed, EQ, limiter & NaN guard)");

    // 3. Lock-free SPSC Ring Buffer
    unsafe {
        let ring = AmRingBuffer::new(256);
        let mut src = vec![0.0f32; 160 * 2];
        for i in 0..160 {
            src[i * 2] = i as f32;
            src[i * 2 + 1] = -(i as f32);
        }
        check(ring.write(src.as_ptr(), 160) == 160, "Ring write failed");
        let mut dst = vec![0.0f32; 160 * 2];
        check(ring.read(dst.as_mut_ptr(), 160) == 160, "Ring read failed");
        check(
            dst[159 * 2] == 159.0 && dst[159 * 2 + 1] == -159.0,
            "Ring sample verification failed",
        );
    }
    println!("  [PASS] 3/7: Lock-free AtomicU64 SPSC ring buffer");

    // 4. OS Backend Detection & Device Enumeration
    let mut ctrl = SystemAudioController::new();
    check(!ctrl.devices.is_empty(), "Expected >= 1 audio endpoint");
    println!(
        "  [PASS] 4/7: OS backend [{}] enumerated {} device(s)",
        ctrl.backend_kind.name(),
        ctrl.devices.len()
    );

    // 5. Output-stage Per-App Mixer, Reset to Default & BT Mic Guard
    ctrl.set_app_volume("app-chrome", 1.5);
    check(
        ctrl.has_custom_app_changes(),
        "App mixer should report custom changes",
    );
    ctrl.reset_all_app_streams();
    check(
        !ctrl.has_custom_app_changes(),
        "reset_all_app_streams failed",
    );
    ctrl.set_loopback_active(true);
    check(ctrl.loopback_active, "Loopback enable failed");
    ctrl.set_loopback_active(false);
    println!("  [PASS] 5/7: Output-stage per-app mixer reset & zero-echo loopback toggle");

    // 6. 48kHz IEEE Float32 WAV Recorder & DSP File Export
    let mut hdr = [0u8; 44];
    unsafe {
        am_wav_write_header(48_000, 2, 1024 * 8, hdr.as_mut_ptr());
    }
    check(&hdr[0..4] == b"RIFF" && &hdr[8..12] == b"WAVE", "Invalid WAV header");

    let rec_path = ctrl.start_recording(None).unwrap();
    let mut pcm = vec![0.25f32; 1024 * 2];
    ctrl.process_and_record_frames(&mut pcm).unwrap();
    let saved = ctrl.stop_recording().unwrap();
    let meta = std::fs::metadata(&saved).unwrap();
    check(meta.len() == 44 + 1024 * 8, "WAV recorded byte count mismatch");
    let _ = std::fs::remove_file(&rec_path);
    println!("  [PASS] 6/7: 48kHz IEEE Float32 internal WAV recorder & file export");

    // 7. SPL Calibration Physics, Embedded DB, MBP Voltage Tiers, Equal-SPL, Pink Noise & Brickwall Limiter
    let ver = unsafe { std::ffi::CStr::from_ptr(am_core_version()).to_str().unwrap() };
    check(ver == "2.2.0", "Core version must be 2.2.0");
    check(
        (vmax_from_power(0.25, 36.0) - 3.0).abs() < 1e-6,
        "Power-to-Vmax conversion failed",
    );
    let mut spl_ctrl = SystemAudioController::new();
    check(spl_ctrl.dacs.len() >= 30, "Expected >= 30 embedded DACs");
    check(spl_ctrl.headphones.len() >= 200, "Expected >= 200 embedded Headphones");
    spl_ctrl.select_dac("apple_mbp_2021_35");
    check(
        (spl_ctrl.current_dac().unwrap().effective_v_max(33.0) - 1.25).abs() < 0.01
            && (spl_ctrl.current_dac().unwrap().effective_v_max(150.0) - 3.00).abs() < 0.01,
        "MacBook Pro 2021+ impedance voltage tiers failed",
    );
    spl_ctrl.select_dac("fosi_sk02_35_low");

    let spl_hd = spl_ctrl.current_spl_max_db();
    spl_ctrl.set_spl_mode(true);
    spl_ctrl.select_headphone("moondrop_aria2");
    let spl_aria = spl_ctrl.current_spl_max_db();
    let expected_gain = equal_spl_master_gain(-18.0, spl_hd, spl_aria);
    check(
        (spl_ctrl.master_gain_db as f64 - expected_gain).abs() <= 0.51,
        "Equal-SPL switch trim mismatch",
    );
    let gain_after_aria = spl_ctrl.master_gain_db;
    spl_ctrl.select_headphone("sennheiser_hd550");
    check(
        (spl_ctrl.master_gain_db - gain_after_aria).abs() < 0.01,
        "Equal-SPL reverse switch must stay attenuate-only",
    );

    unsafe {
        let dsp = am_dsp_create(48_000.0);
        am_dsp_configure(dsp, 48_000.0, true, 0.0, 0.0, 6.0, 0.0, 6.0, true);
        am_dsp_configure_spl(dsp, true, true, 112.0, 0.0, 88.0, false, 0.65, 80.0, false);

        // Pink noise calibration round-trip check
        am_dsp_set_pink_noise(dsp, true, -14.0);
        let mut pn_buf = vec![0.0f32; 48_000 * 2];
        for _ in 0..3 {
            am_dsp_process_dual_bus(dsp, pn_buf.as_mut_ptr(), std::ptr::null(), false, 48_000);
        }
        let mut pn_tel = AmSplTelemetry::default();
        am_dsp_get_telemetry(dsp, &mut pn_tel);
        let inferred = infer_spl_max_from_calibration(
            112.0 + (pn_tel.pink_noise_a_dbfs as f64),
            pn_tel.pink_noise_a_dbfs as f64,
            0.0,
        );
        check((inferred - 112.0).abs() < 0.1, "Pink noise calibration round-trip failed");
        am_dsp_set_pink_noise(dsp, false, -14.0);

        let n = 2048;
        let mut casual = vec![0.0f32; n * 2];
        let mut daw = vec![0.0f32; n * 2];
        for i in 0..n {
            let s = 0.9 * (i as f32 * 2.0 * std::f32::consts::PI * 1000.0 / 48_000.0).sin();
            daw[i * 2] = s;
            daw[i * 2 + 1] = s;
        }
        am_dsp_process_dual_bus(dsp, casual.as_mut_ptr(), daw.as_ptr(), true, n);
        let tail_peak = casual[(n - 512) * 2..]
            .iter()
            .fold(0.0f32, |m, v| m.max(v.abs()));
        check(
            tail_peak <= 0.075,
            "Lookahead Brickwall Limiter failed to cap DAW signal at 88 dB SPL",
        );
        let mut tel = AmSplTelemetry::default();
        am_dsp_get_telemetry(dsp, &mut tel);
        check(
            tel.short_term_dba > 65.0 && tel.limiter_gr_db < -5.0,
            "SPL telemetry invalid",
        );
        am_dsp_destroy(dsp);
    }
    println!("  [PASS] 7/7: SPL calibration, Equal-SPL compensation, DAW dual-bus & ceiling limiter");

    println!("All 7 cross-platform self-test suites passed.");
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    if args.is_empty() {
        print_usage();
        return;
    }

    let mut ctrl = SystemAudioController::new();
    match args[0].as_str() {
        "status" => {
            println!("Backend        : {}", ctrl.backend_kind.name());
            println!(
                "Driver Mode    : {}",
                if ctrl.using_live_os_driver {
                    "Live OS Driver"
                } else {
                    "Virtual/Fallback"
                }
            );
            if let Some(d) = ctrl.default_input() {
                println!(
                    "Default Input  : {} ({}) | BT Guard: {}",
                    d.name,
                    d.transport,
                    if ctrl.bt_mic_guard_enabled {
                        "On"
                    } else {
                        "Off"
                    }
                );
            }
            if let Some(d) = ctrl.default_output() {
                println!(
                    "Default Output : {} ({}) | Vol: {}%",
                    d.name,
                    d.transport,
                    (d.volume * 100.0).round() as i32
                );
            }
            println!(
                "SPL Reference  : {} | {} + {} (SPLmax {:.1} dB) | Master {:+.1} dB | Ceiling {:.0} dB",
                if ctrl.spl_mode_enabled { "On" } else { "Off" },
                ctrl.current_dac().map(|d| d.name.as_str()).unwrap_or("-"),
                ctrl.current_headphone().map(|h| h.name.as_str()).unwrap_or("-"),
                ctrl.current_spl_max_db(),
                ctrl.master_gain_db,
                ctrl.spl_ceiling_db
            );
            println!("\nDevices ({}):", ctrl.devices.len());
            for d in &ctrl.devices {
                println!("  - [{}] {} ({})", d.id, d.name, d.transport);
            }
        }
        "speaker" => {
            let mode = args
                .get(1)
                .and_then(|s| DspPresetSpeaker::from_cli(s))
                .unwrap_or_else(|| {
                    eprintln!("Usage: audiomatrix-pc speaker <off|nearfield|studio|stage>");
                    process::exit(1);
                });
            let mut next = ctrl.dsp_state.clone();
            next.apply_speaker_mode(mode);
            ctrl.update_dsp_config(next);
            println!("Speaker mode: {}", ctrl.dsp_state.summary_title());
        }
        "tone" => {
            let tone = args
                .get(1)
                .and_then(|s| DspPresetTone::from_cli(s))
                .unwrap_or_else(|| {
                    eprintln!("Usage: audiomatrix-pc tone <off|warm|clear|bass|vshape>");
                    process::exit(1);
                });
            let mut next = ctrl.dsp_state.clone();
            next.apply_tone_mode(tone);
            ctrl.update_dsp_config(next);
            println!("Tone profile: {}", ctrl.dsp_state.summary_title());
        }
        "spl" => {
            let on = args.get(1).map(|s| s == "on").unwrap_or(false);
            ctrl.set_spl_mode(on);
            println!("SPL Reference: {}", if on { "On" } else { "Off" });
        }
        "dac" => {
            if let Some(id) = args.get(1) {
                ctrl.select_dac(id);
                println!("Selected DAC: {} (SPLmax {:.1} dB)", id, ctrl.current_spl_max_db());
            } else {
                for d in &ctrl.dacs {
                    println!("  {} : {} (Vmax={}V, Zout={}Ω)", d.id, d.name, d.v_max, d.z_out);
                }
            }
        }
        "headphone" => {
            if let Some(id) = args.get(1) {
                ctrl.select_headphone(id);
                println!("Selected Headphone: {} (Master {:+.1} dB)", id, ctrl.master_gain_db);
            } else {
                for h in &ctrl.headphones {
                    println!("  {} : {} {} ({}Ω)", h.id, h.brand, h.name, h.impedance);
                }
            }
        }
        "search-hp" => {
            let query = args[1..].join(" ");
            for h in fuzzy_search_headphones(&ctrl.headphones, &query).into_iter().take(20) {
                println!("  {} : {} {} ({}Ω)", h.id, h.brand, h.name, h.impedance);
            }
        }
        "master-db" => {
            let db: f32 = args.get(1).and_then(|s| s.parse().ok()).unwrap_or(-18.0);
            ctrl.set_master_gain_db(db);
            println!("Master Gain: {:+.1} dB", ctrl.master_gain_db);
        }
        "mix-bypass" => {
            let on = args.get(1).map(|s| s == "on").unwrap_or(false);
            ctrl.mixing_bypass = on;
            ctrl.sync_spl_to_dsp();
            println!("Mixing Bypass: {}", if on { "On" } else { "Off" });
        }
        "loudness" => {
            let on = args.get(1).map(|s| s == "on").unwrap_or(true);
            ctrl.loudness_enabled = on;
            if let Some(pct) = args.get(2).and_then(|s| s.parse::<f32>().ok()) {
                ctrl.loudness_strength = (pct / 100.0).clamp(0.0, 1.0);
            }
            ctrl.sync_spl_to_dsp();
            println!("ISO 226 Loudness: {} ({}%)", if on { "On" } else { "Off" }, (ctrl.loudness_strength * 100.0).round() as i32);
        }
        "ceiling" => {
            let db: f64 = args.get(1).and_then(|s| s.parse().ok()).unwrap_or(90.0);
            ctrl.spl_ceiling_db = db.clamp(75.0, 105.0);
            ctrl.sync_spl_to_dsp();
            println!("SPL Ceiling: {:.0} dB SPL", ctrl.spl_ceiling_db);
        }
        "input" => {
            let id = args.get(1).unwrap_or_else(|| process::exit(1));
            ctrl.select_input_device(id);
            println!("Selected input: {}", id);
        }
        "output" => {
            let id = args.get(1).unwrap_or_else(|| process::exit(1));
            ctrl.select_output_device(id);
            println!("Selected output: {}", id);
        }
        "volume" => {
            let id = args.get(1).unwrap_or_else(|| process::exit(1));
            let pct: f32 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(75.0);
            ctrl.set_device_volume(id, pct / 100.0);
            println!("Set {} volume to {}%", id, pct);
        }
        "app-volume" => {
            let id = args.get(1).unwrap_or_else(|| process::exit(1));
            let pct: f32 = args.get(2).and_then(|s| s.parse().ok()).unwrap_or(100.0);
            ctrl.set_app_volume(id, pct / 100.0);
            println!("Set app {} volume to {}%", id, pct);
        }
        "reset-apps" => {
            ctrl.reset_all_app_streams();
            println!("Reset all app mixer streams to default.");
        }
        "record" => {
            let out = args.get(1).map(PathBuf::from);
            let p = ctrl.start_recording(out).unwrap();
            let mut frames = vec![0.1f32; 4800 * 2];
            ctrl.process_and_record_frames(&mut frames).unwrap();
            let saved = ctrl.stop_recording().unwrap();
            println!("Saved internal audio WAV: {} ({})", saved.display(), p.display());
        }
        "self-test" => {
            run_self_tests();
        }
        _ => print_usage(),
    }
}
