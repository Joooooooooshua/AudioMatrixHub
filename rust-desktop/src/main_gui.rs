#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use eframe::egui::{
    self, Align, Button, Color32, ComboBox, CornerRadius, Frame, Layout, Margin, RichText,
    ScrollArea, Slider, Stroke, ViewportBuilder,
};

use audiomatrix_rust_core::{
    fuzzy_search_headphones, infer_spl_max_from_calibration, vmax_from_power, AppAudioStream,
    CalibrationMode, DacProfile, DspPresetSpeaker, DspPresetTone, HeadphoneProfile, HeadphoneType,
    SensitivityUnit, SystemAudioController,
};

fn main() -> eframe::Result<()> {
    let options = eframe::NativeOptions {
        viewport: ViewportBuilder::default()
            .with_title("AudioMatrixHub")
            .with_inner_size([376.0, 760.0])
            .with_min_inner_size([340.0, 560.0]),
        ..Default::default()
    };

    eframe::run_native(
        "AudioMatrixHub",
        options,
        Box::new(|cc| {
            configure_dark_theme(&cc.egui_ctx);
            Ok(Box::new(AudioMatrixDesktopApp::new()))
        }),
    )
}

fn configure_dark_theme(ctx: &egui::Context) {
    let mut visuals = egui::Visuals::dark();
    visuals.window_fill = Color32::from_rgb(24, 24, 28);
    visuals.panel_fill = Color32::from_rgb(24, 24, 28);
    visuals.widgets.noninteractive.bg_fill = Color32::from_rgb(35, 35, 42);
    visuals.widgets.inactive.bg_fill = Color32::from_rgb(46, 46, 54);
    visuals.widgets.hovered.bg_fill = Color32::from_rgb(58, 58, 68);
    visuals.widgets.active.bg_fill = Color32::from_rgb(10, 132, 255);
    visuals.selection.bg_fill = Color32::from_rgb(10, 132, 255);
    visuals.selection.stroke = Stroke::new(1.0, Color32::WHITE);
    ctx.set_visuals(visuals);
}

struct AudioMatrixDesktopApp {
    ctrl: SystemAudioController,
    show_tune: bool,
    show_app_mixer: bool,
    show_loopback: bool,
    show_external_chain: bool,
    show_add_gear: bool,
    add_gear_hp: bool,
    new_gear_name: String,
    new_dac_power_mode: bool,
    new_dac_vmax: f64,
    new_dac_watts: f64,
    new_dac_ohms: f64,
    new_dac_zout: f64,
    new_hp_impedance: f64,
    new_hp_unit_mw: bool,
    new_hp_sensitivity: f64,
    new_hp_cal: f64,
    show_unweighted_spl: bool,
    hp_search_query: String,
    dac_search_query: String,
    show_calibration: bool,
    cal_mode_exact: bool,
    cal_ref_dba_text: String,
    knob_tip_dismissed: bool,
    status_flash: Option<String>,
}

impl AudioMatrixDesktopApp {
    fn new() -> Self {
        Self {
            ctrl: SystemAudioController::new(),
            show_tune: false,
            show_app_mixer: false,
            show_loopback: false,
            show_external_chain: false,
            show_add_gear: false,
            add_gear_hp: true,
            new_gear_name: String::new(),
            new_dac_power_mode: false,
            new_dac_vmax: 2.0,
            new_dac_watts: 0.5,
            new_dac_ohms: 32.0,
            new_dac_zout: 0.5,
            new_hp_impedance: 32.0,
            new_hp_unit_mw: false,
            new_hp_sensitivity: 106.0,
            new_hp_cal: 0.0,
            show_unweighted_spl: false,
            hp_search_query: String::new(),
            dac_search_query: String::new(),
            show_calibration: false,
            cal_mode_exact: true,
            cal_ref_dba_text: "70.0".to_string(),
            knob_tip_dismissed: false,
            status_flash: None,
        }
    }

    fn card_frame() -> Frame {
        Frame::new()
            .fill(Color32::from_rgb(35, 35, 42))
            .corner_radius(CornerRadius::same(10))
            .inner_margin(Margin::same(10))
            .stroke(Stroke::new(1.0, Color32::from_rgb(50, 50, 60)))
    }

    fn pill_button(ui: &mut egui::Ui, label: &str, active: bool) -> egui::Response {
        let fill = if active {
            Color32::from_rgb(10, 132, 255)
        } else {
            Color32::from_rgb(48, 48, 56)
        };
        let fg = if active {
            Color32::WHITE
        } else {
            Color32::from_rgb(220, 220, 228)
        };
        ui.add(
            Button::new(RichText::new(label).size(11.0).color(fg))
                .fill(fill)
                .corner_radius(CornerRadius::same(6)),
        )
    }

    fn render_output_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(
                RichText::new("Output")
                    .size(12.0)
                    .strong()
                    .color(Color32::from_rgb(174, 174, 184)),
            );
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                let badge = if self.ctrl.element_host_enabled {
                    "VST3 / AU Host".to_string()
                } else if self.ctrl.spl_mode_enabled {
                    if self.ctrl.mixing_bypass {
                        "Mix Bypass".to_string()
                    } else {
                        "SPL Ref".to_string()
                    }
                } else if self.ctrl.dsp_state.is_enabled() {
                    self.ctrl.dsp_state.summary_title()
                } else {
                    self.ctrl.backend_kind.name().to_string()
                };
                let badge_color = if self.ctrl.spl_mode_enabled && self.ctrl.mixing_bypass {
                    Color32::from_rgb(255, 159, 10)
                } else {
                    Color32::from_rgb(10, 132, 255)
                };
                ui.label(RichText::new(badge).size(10.5).color(badge_color));
            });
        });
        ui.add_space(4.0);

        let outputs: Vec<_> = self
            .ctrl
            .devices
            .iter()
            .filter(|d| d.is_output && !d.is_virtual)
            .cloned()
            .collect();

        Self::card_frame().show(ui, |ui| {
            for dev in &outputs {
                let selected = dev.is_default_output;
                ui.horizontal(|ui| {
                    let dot = if selected { "●" } else { "○" };
                    let resp = ui.selectable_label(
                        selected,
                        RichText::new(format!("{}  {} ({})", dot, dev.name, dev.transport))
                            .size(12.0),
                    );
                    if resp.clicked() {
                        self.ctrl.select_output_device(&dev.id);
                        let _ = self.ctrl.auto_match_dac_for_device(
                            &dev.id,
                            &dev.name,
                            dev.transport == "Built-in",
                        );
                        self.knob_tip_dismissed = false;
                    }
                });

                if selected {
                    if self.ctrl.spl_mode_enabled {
                        let mut db = self.ctrl.master_gain_db;
                        ui.horizontal(|ui| {
                            ui.add_space(16.0);
                            ui.label(
                                RichText::new("DAC 100%")
                                    .size(9.5)
                                    .color(Color32::from_rgb(52, 199, 89)),
                            );
                            if ui.small_button("-").clicked() {
                                self.ctrl.set_master_gain_db(db - 0.5);
                            }
                            if ui
                                .add(Slider::new(&mut db, -60.0..=0.0).step_by(0.5).show_value(false))
                                .changed()
                            {
                                self.ctrl.set_master_gain_db(db);
                            }
                            if ui.small_button("+").clicked() {
                                self.ctrl.set_master_gain_db(db + 0.5);
                            }
                            ui.label(
                                RichText::new(format!("{:+.1} dB", self.ctrl.master_gain_db))
                                    .size(10.5)
                                    .monospace(),
                            );
                        });
                    } else {
                        let mut vol = dev.volume;
                        ui.horizontal(|ui| {
                            ui.add_space(16.0);
                            let changed = ui
                                .add(Slider::new(&mut vol, 0.0..=1.0).show_value(false))
                                .changed();
                            ui.label(
                                RichText::new(format!("{}%", (vol * 100.0).round() as i32))
                                    .size(10.5),
                            );
                            if changed {
                                self.ctrl.set_device_volume(&dev.id, vol);
                            }
                        });
                    }
                }
            }
        });

        ui.add_space(4.0);
        ui.horizontal(|ui| {
            let mut share = self.ctrl.share_audio_enabled;
            if ui.checkbox(&mut share, "Share Audio (Dual Output)").changed() {
                let sec = self.ctrl.secondary_output_id.clone();
                self.ctrl.set_share_audio(share, sec.as_deref());
            }

            if self.ctrl.share_audio_enabled && outputs.len() > 1 {
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let mut cur_sec = self.ctrl.secondary_output_id.clone().unwrap_or_default();
                    let cur_label = outputs
                        .iter()
                        .find(|d| d.id == cur_sec)
                        .map(|d| d.name.clone())
                        .unwrap_or_else(|| "Select".to_string());
                    ComboBox::from_id_salt("share_audio_sec")
                        .selected_text(cur_label)
                        .width(120.0)
                        .show_ui(ui, |ui| {
                            for d in outputs.iter().filter(|d| !d.is_default_output) {
                                if ui.selectable_value(&mut cur_sec, d.id.clone(), &d.name).clicked()
                                {
                                    self.ctrl.set_share_audio(true, Some(&cur_sec));
                                }
                            }
                        });
                });
            }
        });

        if self.ctrl.share_audio_enabled {
            let mut sec_vol = self.ctrl.secondary_volume;
            ui.horizontal(|ui| {
                ui.add_space(18.0);
                ui.label(RichText::new("Device B").size(10.5));
                if ui
                    .add(Slider::new(&mut sec_vol, 0.0..=1.0).show_value(false))
                    .changed()
                {
                    self.ctrl.secondary_volume = sec_vol;
                }
                ui.label(
                    RichText::new(format!("{}%", (sec_vol * 100.0).round() as i32)).size(10.5),
                );
            });
        }
    }

    fn render_spl_reference_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let mut spl_on = self.ctrl.spl_mode_enabled;
            if ui
                .checkbox(&mut spl_on, RichText::new("SPL Reference").size(12.0).strong())
                .changed()
            {
                self.ctrl.set_spl_mode(spl_on);
            }
            if self.ctrl.spl_mode_enabled {
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    if Self::pill_button(ui, "Gear +", self.show_add_gear).clicked() {
                        self.show_add_gear = !self.show_add_gear;
                    }
                    if Self::pill_button(ui, "Calibrate", self.show_calibration).clicked() {
                        self.show_calibration = !self.show_calibration;
                        if !self.show_calibration && self.ctrl.pink_noise_enabled {
                            self.ctrl.set_pink_noise(false);
                        }
                    }
                    let mb_fill = if self.ctrl.mixing_bypass {
                        Color32::from_rgb(255, 159, 10)
                    } else {
                        Color32::from_rgb(48, 48, 56)
                    };
                    if ui
                        .add(
                            Button::new(RichText::new("Mix Bypass").size(10.5).color(Color32::WHITE))
                                .fill(mb_fill)
                                .corner_radius(CornerRadius::same(6)),
                        )
                        .clicked()
                    {
                        self.ctrl.mixing_bypass = !self.ctrl.mixing_bypass;
                        self.ctrl.sync_spl_to_dsp();
                    }
                });
            }
        });

        if !self.ctrl.spl_mode_enabled {
            return;
        }
        ui.add_space(4.0);

        let tel = self.ctrl.telemetry();
        let spl_max = self.ctrl.current_spl_max_db();
        let target_spl = spl_max - 14.0 + self.ctrl.master_gain_db as f64;
        let live_val = if self.show_unweighted_spl {
            tel.short_term_unweighted
        } else {
            tel.short_term_dba
        };
        let peak_val = if self.show_unweighted_spl {
            tel.fast_peak_unweighted
        } else {
            tel.fast_peak_dba
        };
        let spl_color = if live_val >= 82.0 {
            Color32::from_rgb(255, 69, 58)
        } else if live_val >= 75.0 {
            Color32::from_rgb(255, 159, 10)
        } else {
            Color32::from_rgb(52, 199, 89)
        };

        Self::card_frame().show(ui, |ui| {
            if !self.knob_tip_dismissed {
                if let Some(dac) = self.ctrl.current_dac().cloned() {
                    if dac.has_physical_knob {
                        ui.horizontal(|ui| {
                            let tip = dac
                                .knob_instruction
                                .as_deref()
                                .unwrap_or("Confirm physical gain & knob at Max or run Calibrate");
                            ui.label(
                                RichText::new(format!("{}: {}", dac.name, tip))
                                    .size(9.5)
                                    .color(Color32::from_rgb(255, 159, 10)),
                            );
                            if ui.small_button("×").clicked() {
                                self.knob_tip_dismissed = true;
                            }
                        });
                    }
                }
            }

            ui.horizontal(|ui| {
                let unit = if self.show_unweighted_spl {
                    "dB SPL"
                } else {
                    "dBA"
                };
                if ui
                    .selectable_label(
                        false,
                        RichText::new(format!("{:.1} {}", live_val.max(0.0), unit))
                            .size(16.0)
                            .strong()
                            .monospace()
                            .color(spl_color),
                    )
                    .clicked()
                {
                    self.show_unweighted_spl = !self.show_unweighted_spl;
                }
                ui.vertical(|ui| {
                    ui.horizontal(|ui| {
                        ui.label(
                            RichText::new(format!("Peak {:.1}", peak_val.max(0.0)))
                                .size(10.0)
                                .monospace(),
                        );
                        let dose_color = if tel.dose_percent >= 80.0 {
                            Color32::from_rgb(255, 69, 58)
                        } else {
                            Color32::from_rgb(174, 174, 184)
                        };
                        if ui
                            .selectable_label(
                                false,
                                RichText::new(format!("WHO {:.0}%", tel.dose_percent))
                                    .size(10.0)
                                    .monospace()
                                    .color(dose_color),
                            )
                            .clicked()
                        {
                            self.ctrl.dsp_engine.set_dose_percent(0.0);
                        }
                        if let Some(cal) = self.ctrl.active_chain_calibration() {
                            let tag = match cal.mode {
                                CalibrationMode::Exact => "Exact",
                                CalibrationMode::Estimated => "Est.",
                            };
                            ui.label(
                                RichText::new(tag)
                                    .size(9.5)
                                    .color(Color32::from_rgb(52, 199, 89)),
                            );
                        }
                    });
                    ui.label(
                        RichText::new(format!("Max {:.1} | Target {:.0}", spl_max, target_spl))
                            .size(9.5)
                            .weak(),
                    );
                });
                if tel.limiter_gr_db < -0.1 {
                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        ui.label(
                            RichText::new(format!("GR {:.1} dB", tel.limiter_gr_db))
                                .size(10.0)
                                .strong()
                                .color(Color32::from_rgb(255, 69, 58)),
                        );
                    });
                }
            });

            if self.show_calibration {
                ui.separator();
                ui.horizontal(|ui| {
                    ui.selectable_value(&mut self.cal_mode_exact, true, "Meter Ref (Exact)");
                    ui.selectable_value(&mut self.cal_mode_exact, false, "68 dBA Anchor");
                    if self.ctrl.active_chain_calibration().is_some() && ui.small_button("Clear").clicked() {
                        self.ctrl.clear_active_calibration();
                    }
                });
                ui.horizontal(|ui| {
                    let pn_label = if self.ctrl.pink_noise_enabled {
                        "Stop Pink Noise"
                    } else {
                        "Play -14 dBFS Pink Noise"
                    };
                    if Self::pill_button(ui, pn_label, self.ctrl.pink_noise_enabled).clicked() {
                        let next_pn = !self.ctrl.pink_noise_enabled;
                        self.ctrl.set_pink_noise(next_pn);
                    }
                    if self.cal_mode_exact {
                        ui.label(RichText::new("Ref dBA:").size(10.0));
                        ui.add(egui::TextEdit::singleline(&mut self.cal_ref_dba_text).desired_width(44.0));
                    }
                });
                let ref_dba: f64 = if self.cal_mode_exact {
                    self.cal_ref_dba_text.trim().parse().unwrap_or(70.0)
                } else {
                    68.0
                };
                let inferred = infer_spl_max_from_calibration(
                    ref_dba,
                    tel.pink_noise_a_dbfs as f64,
                    self.ctrl.master_gain_db as f64,
                );
                ui.horizontal(|ui| {
                    ui.label(RichText::new(format!("Inferred SPLmax {:.1} dB", inferred)).size(10.0).weak());
                    if ui.button(if self.cal_mode_exact { "Save Exact" } else { "Anchor 68 dBA" }).clicked() {
                        let mode = if self.cal_mode_exact {
                            CalibrationMode::Exact
                        } else {
                            CalibrationMode::Estimated
                        };
                        self.ctrl.apply_guided_calibration(ref_dba, mode);
                        self.ctrl.set_pink_noise(false);
                        self.show_calibration = false;
                    }
                });
            }

            ui.add_space(4.0);
            let dac_name = self
                .ctrl
                .current_dac()
                .map(|d| d.name.clone())
                .unwrap_or_default();
            let mut sel_dac = self.ctrl.selected_dac_id.clone();
            ui.horizontal(|ui| {
                ui.label(RichText::new("DAC").size(10.5).weak());
                ComboBox::from_id_salt("spl_dac_combo")
                    .selected_text(dac_name)
                    .width(230.0)
                    .show_ui(ui, |ui| {
                        ui.add(
                            egui::TextEdit::singleline(&mut self.dac_search_query)
                                .hint_text("Search DACs..."),
                        );
                        let q = self.dac_search_query.to_lowercase();
                        for d in &self.ctrl.dacs {
                            if q.is_empty() || d.name.to_lowercase().contains(&q) || d.brand.to_lowercase().contains(&q) {
                                if ui.selectable_value(&mut sel_dac, d.id.clone(), &d.name).clicked() {
                                    break;
                                }
                            }
                        }
                    });
            });
            if sel_dac != self.ctrl.selected_dac_id {
                self.ctrl.select_dac(&sel_dac);
            }

            let hp_name = self
                .ctrl
                .current_headphone()
                .map(|h| format!("{} {}", h.brand, h.name).trim().to_string())
                .unwrap_or_default();
            let mut sel_hp = self.ctrl.selected_headphone_id.clone();
            let mut toggle_pin: Option<String> = None;
            let pinned_snapshot = self.ctrl.pinned_headphone_ids.clone();
            let filtered_hps: Vec<HeadphoneProfile> = {
                let mut list: Vec<HeadphoneProfile> = fuzzy_search_headphones(&self.ctrl.headphones, &self.hp_search_query)
                    .into_iter()
                    .cloned()
                    .collect();
                list.sort_by(|a, b| {
                    let ap = pinned_snapshot.contains(&a.id);
                    let bp = pinned_snapshot.contains(&b.id);
                    bp.cmp(&ap)
                });
                list.truncate(80);
                list
            };
            ui.horizontal(|ui| {
                ui.label(RichText::new("HP").size(10.5).weak());
                ComboBox::from_id_salt("spl_hp_combo")
                    .selected_text(hp_name)
                    .width(235.0)
                    .show_ui(ui, |ui| {
                        ui.add(
                            egui::TextEdit::singleline(&mut self.hp_search_query)
                                .hint_text("Search 360+ headphones..."),
                        );
                        for h in &filtered_hps {
                            let is_pin = pinned_snapshot.contains(&h.id);
                            let label = if h.brand.is_empty() {
                                format!("{} ({}Ω)", h.name, h.impedance.round() as i32)
                            } else {
                                format!("{} {} ({}Ω)", h.brand, h.name, h.impedance.round() as i32)
                            };
                            ui.horizontal(|ui| {
                                if ui.small_button(if is_pin { "★" } else { "☆" }).clicked() {
                                    toggle_pin = Some(h.id.clone());
                                }
                                ui.selectable_value(&mut sel_hp, h.id.clone(), label);
                            });
                        }
                    });
            });
            if let Some(pid) = toggle_pin {
                if let Some(pos) = self.ctrl.pinned_headphone_ids.iter().position(|x| x == &pid) {
                    self.ctrl.pinned_headphone_ids.remove(pos);
                } else {
                    self.ctrl.pinned_headphone_ids.push(pid);
                }
            }
            if sel_hp != self.ctrl.selected_headphone_id {
                self.ctrl.select_headphone(&sel_hp);
            }

            if self.show_add_gear {
                ui.separator();
                ui.horizontal(|ui| {
                    ui.selectable_value(&mut self.add_gear_hp, true, "Headphone");
                    ui.selectable_value(&mut self.add_gear_hp, false, "DAC");
                });
                ui.text_edit_singleline(&mut self.new_gear_name);
                if self.add_gear_hp {
                    ui.horizontal(|ui| {
                        ui.label("Z:");
                        ui.add(egui::DragValue::new(&mut self.new_hp_impedance).speed(1.0));
                        ui.checkbox(&mut self.new_hp_unit_mw, "dB/mW");
                        ui.label("Sens:");
                        ui.add(egui::DragValue::new(&mut self.new_hp_sensitivity).speed(0.5));
                        if ui.button("Add").clicked() && !self.new_gear_name.trim().is_empty() {
                            let id = format!("hp_custom_{}", self.ctrl.headphones.len());
                            self.ctrl.headphones.push(HeadphoneProfile {
                                id: id.clone(),
                                brand: "Custom".to_string(),
                                name: self.new_gear_name.trim().to_string(),
                                aliases: Vec::new(),
                                r#type: HeadphoneType::OpenBack,
                                impedance: self.new_hp_impedance.max(1.0),
                                sensitivity_unit: if self.new_hp_unit_mw {
                                    SensitivityUnit::DbPerMw
                                } else {
                                    SensitivityUnit::DbPerVrms
                                },
                                sensitivity_value: self.new_hp_sensitivity,
                                cal_offset: self.new_hp_cal,
                                source: Some("custom".to_string()),
                            });
                            self.ctrl.select_headphone(&id);
                            self.new_gear_name.clear();
                            self.show_add_gear = false;
                        }
                    });
                } else {
                    ui.horizontal(|ui| {
                        ui.checkbox(&mut self.new_dac_power_mode, "W@Ω");
                        if self.new_dac_power_mode {
                            ui.add(egui::DragValue::new(&mut self.new_dac_watts).speed(0.05));
                            ui.label("@");
                            ui.add(egui::DragValue::new(&mut self.new_dac_ohms).speed(1.0));
                        } else {
                            ui.label("Vrms:");
                            ui.add(egui::DragValue::new(&mut self.new_dac_vmax).speed(0.1));
                        }
                        ui.label("Zout:");
                        ui.add(egui::DragValue::new(&mut self.new_dac_zout).speed(0.1));
                        if ui.button("Add").clicked() && !self.new_gear_name.trim().is_empty() {
                            let vmax = if self.new_dac_power_mode {
                                vmax_from_power(self.new_dac_watts, self.new_dac_ohms)
                            } else {
                                self.new_dac_vmax
                            };
                            let id = format!("dac_custom_{}", self.ctrl.dacs.len());
                            self.ctrl.dacs.push(DacProfile::simple(
                                id.clone(),
                                self.new_gear_name.trim().to_string(),
                                vmax.max(0.05),
                                self.new_dac_zout.max(0.0),
                            ));
                            self.ctrl.select_dac(&id);
                            self.new_gear_name.clear();
                            self.show_add_gear = false;
                        }
                    });
                }
            }

            ui.add_space(3.0);
            let mut changed_spl = false;
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(
                        !self.ctrl.mixing_bypass,
                        egui::Checkbox::new(&mut self.ctrl.loudness_enabled, "ISO 226"),
                    )
                    .changed()
                {
                    changed_spl = true;
                }
                if ui
                    .add_enabled(
                        self.ctrl.loudness_enabled && !self.ctrl.mixing_bypass,
                        Slider::new(&mut self.ctrl.loudness_strength, 0.0..=1.0).show_value(false),
                    )
                    .changed()
                {
                    changed_spl = true;
                }
                let pct = (self.ctrl.loudness_strength * 100.0).round() as i32;
                let iso_txt = if !self.ctrl.loudness_enabled || self.ctrl.mixing_bypass {
                    format!("{}% · Off", pct)
                } else if tel.loudness_bass_db > 0.15 {
                    format!("{}% · +{:.1} dB", pct, tel.loudness_bass_db)
                } else {
                    format!("{}% · Flat", pct)
                };
                ui.label(RichText::new(iso_txt).size(10.0));
            });
            ui.horizontal(|ui| {
                ui.label(RichText::new("Ceiling").size(10.5));
                if ui
                    .add(Slider::new(&mut self.ctrl.spl_ceiling_db, 75.0..=105.0).step_by(1.0))
                    .changed()
                {
                    changed_spl = true;
                }
                if self.ctrl.spl_ceiling_db < target_spl + 12.0 {
                    ui.label(
                        RichText::new("!")
                            .size(10.5)
                            .strong()
                            .color(Color32::from_rgb(255, 159, 10)),
                    )
                    .on_hover_text("Ceiling limits instantaneous peaks; leave 12–15 dB above average listening level to avoid compressing drum transients.");
                }
                ui.label(RichText::new("dB").size(10.0).weak());
            });
            ui.horizontal(|ui| {
                if ui
                    .add_enabled(
                        !self.ctrl.mixing_bypass,
                        egui::Checkbox::new(&mut self.ctrl.casual_agc_enabled, "Casual AGC"),
                    )
                    .changed()
                {
                    changed_spl = true;
                }
                ui.label(RichText::new("Ref SPL").size(10.0).weak());
                if ui
                    .add(Slider::new(&mut self.ctrl.ref_spl_db, 70.0..=90.0).step_by(1.0))
                    .changed()
                {
                    changed_spl = true;
                }
            });
            if changed_spl {
                self.ctrl.sync_spl_to_dsp();
            }
        });
    }

    fn render_dsp_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(
                RichText::new("Built-in Sound")
                    .size(12.0)
                    .strong()
                    .color(Color32::from_rgb(174, 174, 184)),
            );
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if Self::pill_button(ui, "Tune", self.show_tune).clicked() {
                    self.show_tune = !self.show_tune;
                }
            });
        });
        ui.add_space(4.0);

        ui.horizontal(|ui| {
            ui.label(RichText::new("Speaker").size(10.5).weak());
            for mode in DspPresetSpeaker::ALL {
                let active = self.ctrl.dsp_state.speaker_mode == mode
                    && !self.ctrl.element_host_enabled;
                if Self::pill_button(ui, mode.title(), active).clicked() {
                    let mut next = self.ctrl.dsp_state.clone();
                    next.apply_speaker_mode(mode);
                    self.ctrl.element_host_enabled = false;
                    self.ctrl.update_dsp_config(next);
                }
            }
        });

        ui.add_space(4.0);
        ui.horizontal(|ui| {
            ui.label(RichText::new("Tone EQ").size(10.5).weak());
            for tone in DspPresetTone::ALL {
                let active =
                    self.ctrl.dsp_state.tone_mode == tone && !self.ctrl.element_host_enabled;
                if Self::pill_button(ui, tone.title(), active).clicked() {
                    let mut next = self.ctrl.dsp_state.clone();
                    next.apply_tone_mode(tone);
                    self.ctrl.element_host_enabled = false;
                    self.ctrl.update_dsp_config(next);
                }
            }
        });

        if self.show_tune {
            ui.add_space(6.0);
            Self::card_frame().show(ui, |ui| {
                let mut next = self.ctrl.dsp_state.clone();
                let mut changed = false;

                ui.horizontal(|ui| {
                    ui.label(RichText::new("Crossfeed").size(11.0));
                    changed |= ui
                        .add(Slider::new(&mut next.crossfeed, 0.0..=1.0).show_value(false))
                        .changed();
                    ui.label(RichText::new(format!("{}%", (next.crossfeed * 100.0).round() as i32)).size(10.5));
                });
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Room     ").size(11.0));
                    changed |= ui
                        .add(Slider::new(&mut next.room, 0.0..=1.0).show_value(false))
                        .changed();
                    ui.label(RichText::new(format!("{}%", (next.room * 100.0).round() as i32)).size(10.5));
                });
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Bass     ").size(11.0));
                    changed |= ui
                        .add(Slider::new(&mut next.bass_db, -6.0..=6.0).show_value(false))
                        .changed();
                    ui.label(RichText::new(format!("{:+.1} dB", next.bass_db)).size(10.5));
                });
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Mid      ").size(11.0));
                    changed |= ui
                        .add(Slider::new(&mut next.mid_db, -6.0..=6.0).show_value(false))
                        .changed();
                    ui.label(RichText::new(format!("{:+.1} dB", next.mid_db)).size(10.5));
                });
                ui.horizontal(|ui| {
                    ui.label(RichText::new("Treble   ").size(11.0));
                    changed |= ui
                        .add(Slider::new(&mut next.treble_db, -6.0..=6.0).show_value(false))
                        .changed();
                    ui.label(RichText::new(format!("{:+.1} dB", next.treble_db)).size(10.5));
                });
                changed |= ui
                    .checkbox(&mut next.limiter_enabled, "Safe Headroom Soft Limiter")
                    .changed();

                if changed {
                    self.ctrl.update_dsp_config(next);
                }
            });
        }
    }

    fn render_input_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            ui.label(
                RichText::new("Input")
                    .size(12.0)
                    .strong()
                    .color(Color32::from_rgb(174, 174, 184)),
            );
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                let guard_label = if self.ctrl.bt_mic_guard_enabled {
                    "BT Mic Guard On"
                } else {
                    "BT Mic Guard Off"
                };
                if Self::pill_button(ui, guard_label, self.ctrl.bt_mic_guard_enabled).clicked() {
                    self.ctrl.bt_mic_guard_enabled = !self.ctrl.bt_mic_guard_enabled;
                    if self.ctrl.bt_mic_guard_enabled {
                        self.ctrl.enforce_bt_mic_guard();
                    }
                }
            });
        });
        ui.add_space(4.0);

        let inputs: Vec<_> = self
            .ctrl
            .devices
            .iter()
            .filter(|d| d.is_input)
            .cloned()
            .collect();

        Self::card_frame().show(ui, |ui| {
            for dev in inputs {
                let selected = dev.is_default_input;
                let dot = if selected { "●" } else { "○" };
                if ui
                    .selectable_label(
                        selected,
                        RichText::new(format!("{}  {} ({})", dot, dev.name, dev.transport))
                            .size(12.0),
                    )
                    .clicked()
                {
                    self.ctrl.select_input_device(&dev.id);
                }
            }
        });
    }

    fn render_app_mixer_section(&mut self, ui: &mut egui::Ui) {
        let custom = self.ctrl.has_custom_app_changes();
        ui.horizontal(|ui| {
            let arrow = if self.show_app_mixer { "▾" } else { "▸" };
            if ui
                .selectable_label(
                    false,
                    RichText::new(format!("{}  App Mixer & Routing", arrow))
                        .size(12.0)
                        .strong(),
                )
                .clicked()
            {
                self.show_app_mixer = !self.show_app_mixer;
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                if self.show_app_mixer || custom {
                    let btn = ui.add_enabled(
                        custom,
                        Button::new(RichText::new("Reset to Default").size(10.5))
                            .corner_radius(CornerRadius::same(5)),
                    );
                    if btn.clicked() {
                        self.ctrl.reset_all_app_streams();
                    }
                } else {
                    ui.label(RichText::new("Default").size(10.5).weak());
                }
            });
        });

        if !self.show_app_mixer {
            return;
        }

        let outputs: Vec<_> = self
            .ctrl
            .devices
            .iter()
            .filter(|d| d.is_output)
            .cloned()
            .collect();
        let apps: Vec<AppAudioStream> = self.ctrl.apps.clone();

        Self::card_frame().show(ui, |ui| {
            for app in apps {
                ui.horizontal(|ui| {
                    let dot_color = if app.is_producing_audio {
                        Color32::from_rgb(52, 199, 89)
                    } else {
                        Color32::from_rgb(90, 90, 98)
                    };
                    ui.label(RichText::new("●").size(8.0).color(dot_color));
                    ui.label(RichText::new(&app.app_name).size(11.5).strong());

                    ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                        let is_daw = self.ctrl.is_daw_app(&app);
                        if Self::pill_button(ui, "DAW", is_daw).clicked() {
                            let low_id = app.id.to_lowercase();
                            let low_bin = app.binary_name.to_lowercase();
                            if is_daw {
                                self.ctrl
                                    .daw_app_ids
                                    .retain(|k| !low_bin.contains(k) && !low_id.contains(k));
                            } else {
                                self.ctrl.daw_app_ids.push(low_id);
                            }
                        }
                        let mut selected_target = app.target_device_id.clone().unwrap_or_default();
                        let cur_name = outputs
                            .iter()
                            .find(|d| d.id == selected_target)
                            .map(|d| d.name.clone())
                            .unwrap_or_else(|| "System Default".to_string());
                        ComboBox::from_id_salt(format!("route_{}", app.id))
                            .selected_text(cur_name)
                            .width(120.0)
                            .show_ui(ui, |ui| {
                                if ui
                                    .selectable_value(
                                        &mut selected_target,
                                        String::new(),
                                        "System Default",
                                    )
                                    .clicked()
                                {
                                    self.ctrl.route_app(&app.id, None);
                                }
                                for dev in &outputs {
                                    if ui
                                        .selectable_value(
                                            &mut selected_target,
                                            dev.id.clone(),
                                            &dev.name,
                                        )
                                        .clicked()
                                    {
                                        self.ctrl.route_app(&app.id, Some(&dev.id));
                                    }
                                }
                            });
                    });
                });

                ui.horizontal(|ui| {
                    let mute_label = if app.is_muted { "Muted" } else { "Vol" };
                    if Self::pill_button(ui, mute_label, app.is_muted).clicked() {
                        self.ctrl.toggle_app_mute(&app.id);
                    }
                    let mut vol = app.volume;
                    let slider = ui.add_enabled(
                        !app.is_muted,
                        Slider::new(&mut vol, 0.0..=2.0).show_value(false),
                    );
                    if slider.changed() {
                        self.ctrl.set_app_volume(&app.id, vol);
                    }
                    if ui
                        .selectable_label(false, format!("{}%", (vol * 100.0).round() as i32))
                        .clicked()
                    {
                        self.ctrl.set_app_volume(&app.id, 1.0);
                    }
                });
                ui.add_space(4.0);
            }
        });
    }

    fn render_loopback_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let arrow = if self.show_loopback { "▾" } else { "▸" };
            if ui
                .selectable_label(
                    false,
                    RichText::new(format!("{}  Loopback & Recorder", arrow))
                        .size(12.0)
                        .strong(),
                )
                .clicked()
            {
                self.show_loopback = !self.show_loopback;
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                let badge = if self.ctrl.is_recording {
                    "Recording"
                } else if self.ctrl.loopback_active {
                    "Live"
                } else {
                    "Off"
                };
                ui.label(RichText::new(badge).size(10.5).weak());
            });
        });

        if !self.show_loopback {
            return;
        }

        let bus_options = self.ctrl.loopback_bus_options();
        Self::card_frame().show(ui, |ui| {
            ui.horizontal(|ui| {
                let mut lb = self.ctrl.loopback_active;
                if ui.checkbox(&mut lb, "Loopback to Virtual Input").changed() {
                    self.ctrl.set_loopback_active(lb);
                }
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    let has_mix = self.ctrl.has_custom_loopback_mix();
                    if ui
                        .add_enabled(has_mix, Button::new(RichText::new("Reset Mix").size(10.5)))
                        .clicked()
                    {
                        self.ctrl.reset_loopback_mix();
                    }
                });
            });

            ui.horizontal(|ui| {
                ui.label(RichText::new("Target Bus").size(10.5).weak());
                ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                    ComboBox::from_id_salt("loopback_bus")
                        .selected_text(&self.ctrl.loopback_target_bus)
                        .width(195.0)
                        .show_ui(ui, |ui| {
                            for b in &bus_options {
                                ui.selectable_value(
                                    &mut self.ctrl.loopback_target_bus,
                                    b.clone(),
                                    b,
                                );
                            }
                        });
                });
            });

            ui.separator();

            // Microphone channel
            ui.horizontal(|ui| {
                ui.checkbox(&mut self.ctrl.loopback_include_mic, "Mic");
                let mut gain = self.ctrl.loopback_mic_gain;
                if ui
                    .add_enabled(
                        self.ctrl.loopback_include_mic,
                        Slider::new(&mut gain, 0.0..=2.5).show_value(false),
                    )
                    .changed()
                {
                    self.ctrl.loopback_mic_gain = gain;
                }
                ui.label(RichText::new(format!("{}%", (gain * 100.0).round() as i32)).size(10.5));
            });

            // System audio master
            ui.horizontal(|ui| {
                ui.label(RichText::new("System Audio").size(11.0));
                ui.add(Slider::new(&mut self.ctrl.loopback_sys_gain, 0.0..=2.0).show_value(false));
                ui.label(
                    RichText::new(format!(
                        "{}%",
                        (self.ctrl.loopback_sys_gain * 100.0).round() as i32
                    ))
                    .size(10.5),
                );
            });

            // Per-app loopback mix channels
            let app_ids: Vec<(String, String)> = self
                .ctrl
                .apps
                .iter()
                .map(|a| (a.id.clone(), a.app_name.clone()))
                .collect();
            for (app_id, app_name) in app_ids {
                if let Some(ch) = self.ctrl.loopback_channels.get_mut(&app_id) {
                    ui.horizontal(|ui| {
                        ui.checkbox(&mut ch.included, &app_name);
                        ui.add_enabled(
                            ch.included,
                            Slider::new(&mut ch.gain, 0.0..=2.0).show_value(false),
                        );
                        ui.label(
                            RichText::new(if ch.included {
                                format!("{}%", (ch.gain * 100.0).round() as i32)
                            } else {
                                "Off".to_string()
                            })
                            .size(10.5),
                        );
                    });
                }
            }

            ui.separator();

            ui.horizontal(|ui| {
                let rec_label = if self.ctrl.is_recording {
                    "Stop Recording"
                } else {
                    "Record Internal Audio (WAV)"
                };
                if Self::pill_button(ui, rec_label, self.ctrl.is_recording).clicked() {
                    if self.ctrl.is_recording {
                        if let Some(p) = self.ctrl.stop_recording() {
                            self.status_flash = Some(format!("Saved: {}", p.display()));
                        }
                    } else if let Ok(p) = self.ctrl.start_recording(None) {
                        let mut sample_buf = vec![0.1f32; 1024 * 2];
                        let _ = self.ctrl.process_and_record_frames(&mut sample_buf);
                        self.status_flash = Some(format!("Recording -> {}", p.display()));
                    }
                }
            });
        });
    }

    fn render_external_vst_section(&mut self, ui: &mut egui::Ui) {
        ui.horizontal(|ui| {
            let arrow = if self.show_external_chain {
                "▾"
            } else {
                "▸"
            };
            if ui
                .selectable_label(
                    false,
                    RichText::new(format!("{}  External VST3 / AU Chain", arrow))
                        .size(12.0)
                        .strong(),
                )
                .clicked()
            {
                self.show_external_chain = !self.show_external_chain;
            }
            ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                let badge = if self.ctrl.element_host_enabled {
                    "Active"
                } else {
                    "Optional"
                };
                ui.label(RichText::new(badge).size(10.5).weak());
            });
        });

        if !self.show_external_chain {
            return;
        }

        Self::card_frame().show(ui, |ui| {
            ui.checkbox(&mut self.ctrl.element_host_enabled, "Route via Element Host (OSC)");
            for idx in 0..self.ctrl.element_slots.len() {
                let (name, bypassed) = self.ctrl.element_slots[idx].clone();
                ui.horizontal(|ui| {
                    if Self::pill_button(ui, &name, !bypassed).clicked() {
                        self.ctrl.send_element_slot_bypass(idx, !bypassed);
                    }
                });
            }
        });
    }
}

impl eframe::App for AudioMatrixDesktopApp {
    fn ui(&mut self, ui: &mut egui::Ui, _frame: &mut eframe::Frame) {
        let panel_frame = Frame::new()
            .fill(Color32::from_rgb(24, 24, 28))
            .inner_margin(Margin::same(12));

        egui::CentralPanel::default()
            .frame(panel_frame)
            .show(ui, |ui| {
                ScrollArea::vertical().show(ui, |ui| {
                    ui.set_min_width(ui.available_width());
                    self.render_output_section(ui);
                    ui.add_space(6.0);
                    ui.separator();
                    ui.add_space(6.0);
                    self.render_spl_reference_section(ui);
                    ui.add_space(6.0);
                    ui.separator();
                    ui.add_space(6.0);
                    self.render_dsp_section(ui);
                    ui.add_space(6.0);
                    ui.separator();
                    ui.add_space(6.0);
                    self.render_input_section(ui);
                    ui.add_space(6.0);
                    ui.separator();
                    ui.add_space(6.0);
                    self.render_app_mixer_section(ui);
                    ui.add_space(4.0);
                    self.render_loopback_section(ui);
                    ui.add_space(4.0);
                    self.render_external_vst_section(ui);

                    if let Some(ref msg) = self.status_flash {
                        ui.add_space(6.0);
                        ui.label(RichText::new(msg).size(10.0).color(Color32::from_rgb(52, 199, 89)));
                    }

                    ui.add_space(8.0);
                    ui.separator();
                    ui.horizontal(|ui| {
                        if ui.button("Refresh").clicked() {
                            self.ctrl.refresh_all();
                        }
                        ui.with_layout(Layout::right_to_left(Align::Center), |ui| {
                            ui.label(
                                RichText::new(format!(
                                    "Rust Core v2.2.0 ({})",
                                    self.ctrl.backend_kind.name()
                                ))
                                .size(10.0)
                                .weak(),
                            );
                        });
                    });
                });
            });
    }
}
