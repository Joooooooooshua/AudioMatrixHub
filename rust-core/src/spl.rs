use std::collections::HashMap;
use std::f64::consts::PI;

pub const EMBEDDED_DACS_JSON: &str = include_str!("../../gear-db/dacs_db.json");
pub const EMBEDDED_HEADPHONES_JSON: &str = include_str!("../../gear-db/headphones_db.json");
const EMBEDDED_DACS_CSTR: &str = concat!(include_str!("../../gear-db/dacs_db.json"), "\0");
const EMBEDDED_HPS_CSTR: &str = concat!(include_str!("../../gear-db/headphones_db.json"), "\0");

#[no_mangle]
pub extern "C" fn am_gear_embedded_dacs_json() -> *const std::os::raw::c_char {
    EMBEDDED_DACS_CSTR.as_ptr() as *const std::os::raw::c_char
}

#[no_mangle]
pub extern "C" fn am_gear_embedded_headphones_json() -> *const std::os::raw::c_char {
    EMBEDDED_HPS_CSTR.as_ptr() as *const std::os::raw::c_char
}

#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct AmSplTelemetry {
    pub short_term_dba: f32,
    pub short_term_unweighted: f32,
    pub fast_peak_dba: f32,
    pub fast_peak_unweighted: f32,
    pub limiter_gr_db: f32,
    pub dose_percent: f64,
    pub spl_max_db: f32,
    pub target_spl_db: f32,
    pub loudness_bass_db: f32,
    pub pink_noise_a_dbfs: f32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SensitivityUnit {
    DbPerVrms,
    DbPerMw,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum HeadphoneType {
    #[default]
    OpenBack,
    ClosedBack,
    Iem,
    OnEar,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ImpedanceVoltageTier {
    pub min_ohms: f64,
    pub max_ohms: f64,
    pub v_max: f64,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct DacMatchRule {
    pub is_built_in: Option<bool>,
    pub macbook_pro_high_z: Option<bool>,
    pub usb_ids: Vec<String>,
    pub usb_vid: Option<String>,
    pub usb_pid: Option<String>,
    pub name_regex: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct DacProfile {
    pub id: String,
    pub brand: String,
    pub name: String,
    pub aliases: Vec<String>,
    pub r#match: Option<DacMatchRule>,
    pub has_physical_knob: bool,
    pub knob_instruction: Option<String>,
    pub v_max: f64,
    pub z_out: f64,
    pub impedance_voltage_tiers: Option<Vec<ImpedanceVoltageTier>>,
}

impl DacProfile {
    pub fn simple(id: impl Into<String>, name: impl Into<String>, v_max: f64, z_out: f64) -> Self {
        Self {
            id: id.into(),
            brand: String::new(),
            name: name.into(),
            aliases: Vec::new(),
            r#match: None,
            has_physical_knob: false,
            knob_instruction: None,
            v_max,
            z_out,
            impedance_voltage_tiers: None,
        }
    }

    /// Selects impedance-aware DAC voltage if `impedanceVoltageTiers` is defined (e.g. MacBook Pro 2021+).
    pub fn effective_v_max(&self, z_hp: f64) -> f64 {
        if let Some(tiers) = &self.impedance_voltage_tiers {
            for t in tiers {
                if z_hp >= t.min_ohms && z_hp <= t.max_ohms {
                    return t.v_max.max(0.01);
                }
            }
        }
        self.v_max.max(0.01)
    }

    pub fn matches_id(&self, query_id: &str) -> bool {
        self.id == query_id || self.aliases.iter().any(|a| a == query_id)
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct HeadphoneProfile {
    pub id: String,
    pub brand: String,
    pub name: String,
    pub aliases: Vec<String>,
    pub r#type: HeadphoneType,
    pub impedance: f64,
    pub sensitivity_unit: SensitivityUnit,
    pub sensitivity_value: f64,
    pub cal_offset: f64,
    pub source: Option<String>,
}

impl HeadphoneProfile {
    pub fn matches_id(&self, query_id: &str) -> bool {
        self.id == query_id || self.aliases.iter().any(|a| a == query_id)
    }

    pub fn spl_max_on(&self, dac: &DacProfile, chain_cal_offset: f64) -> f64 {
        let eff_v = dac.effective_v_max(self.impedance);
        compute_spl_max(
            eff_v,
            dac.z_out,
            self.impedance,
            self.sensitivity_value,
            self.sensitivity_unit == SensitivityUnit::DbPerMw,
            self.cal_offset + chain_cal_offset,
        )
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CalibrationMode {
    Exact,
    Estimated,
}

#[derive(Debug, Clone, PartialEq)]
pub struct CalibrationEntry {
    pub dac_id: String,
    pub headphone_id: String,
    pub offset_db: f64,
    pub mode: CalibrationMode,
}

mod mini_json {
    #[derive(Debug)]
    pub enum Val {
        Null,
        Bool(bool),
        Num(f64),
        Str(String),
        Arr(Vec<Val>),
        Obj(Vec<(String, Val)>),
    }

    impl Val {
        pub fn get(&self, key: &str) -> Option<&Val> {
            match self {
                Val::Obj(entries) => entries.iter().find(|(k, _)| k == key).map(|(_, v)| v),
                _ => None,
            }
        }
        pub fn as_str(&self) -> Option<&str> {
            match self {
                Val::Str(s) => Some(s.as_str()),
                _ => None,
            }
        }
        pub fn as_f64(&self) -> Option<f64> {
            match self {
                Val::Num(n) => Some(*n),
                _ => None,
            }
        }
        pub fn as_bool(&self) -> Option<bool> {
            match self {
                Val::Bool(b) => Some(*b),
                _ => None,
            }
        }
        pub fn as_arr(&self) -> Option<&[Val]> {
            match self {
                Val::Arr(a) => Some(a.as_slice()),
                _ => None,
            }
        }
    }

    struct Parser<'a> {
        b: &'a [u8],
        i: usize,
    }

    impl<'a> Parser<'a> {
        fn skip_ws(&mut self) {
            while self.i < self.b.len() && self.b[self.i].is_ascii_whitespace() {
                self.i += 1;
            }
        }
        fn parse_val(&mut self) -> Result<Val, ()> {
            self.skip_ws();
            if self.i >= self.b.len() {
                return Err(());
            }
            match self.b[self.i] {
                b'{' => self.parse_obj(),
                b'[' => self.parse_arr(),
                b'"' => self.parse_str().map(Val::Str),
                b't' if self.b[self.i..].starts_with(b"true") => {
                    self.i += 4;
                    Ok(Val::Bool(true))
                }
                b'f' if self.b[self.i..].starts_with(b"false") => {
                    self.i += 5;
                    Ok(Val::Bool(false))
                }
                b'n' if self.b[self.i..].starts_with(b"null") => {
                    self.i += 4;
                    Ok(Val::Null)
                }
                b'-' | b'0'..=b'9' => self.parse_num(),
                _ => Err(()),
            }
        }
        fn parse_str(&mut self) -> Result<String, ()> {
            if self.b[self.i] != b'"' {
                return Err(());
            }
            self.i += 1;
            let mut out = String::new();
            while self.i < self.b.len() {
                let c = self.b[self.i];
                if c == b'"' {
                    self.i += 1;
                    return Ok(out);
                }
                if c == b'\\' {
                    self.i += 1;
                    if self.i >= self.b.len() {
                        return Err(());
                    }
                    let esc = self.b[self.i];
                    self.i += 1;
                    match esc {
                        b'"' => out.push('"'),
                        b'\\' => out.push('\\'),
                        b'/' => out.push('/'),
                        b'n' => out.push('\n'),
                        b'r' => out.push('\r'),
                        b't' => out.push('\t'),
                        b'u' if self.i + 4 <= self.b.len() => {
                            let hex = std::str::from_utf8(&self.b[self.i..self.i + 4]).map_err(|_| ())?;
                            let code = u32::from_str_radix(hex, 16).map_err(|_| ())?;
                            if let Some(ch) = char::from_u32(code) {
                                out.push(ch);
                            }
                            self.i += 4;
                        }
                        other => out.push(other as char),
                    }
                } else {
                    let start = self.i;
                    while self.i < self.b.len() && self.b[self.i] != b'"' && self.b[self.i] != b'\\' {
                        self.i += 1;
                    }
                    let chunk = std::str::from_utf8(&self.b[start..self.i]).map_err(|_| ())?;
                    out.push_str(chunk);
                }
            }
            Err(())
        }
        fn parse_num(&mut self) -> Result<Val, ()> {
            let start = self.i;
            if self.b[self.i] == b'-' {
                self.i += 1;
            }
            while self.i < self.b.len()
                && (self.b[self.i].is_ascii_digit()
                    || matches!(self.b[self.i], b'.' | b'e' | b'E' | b'+' | b'-'))
            {
                self.i += 1;
            }
            let s = std::str::from_utf8(&self.b[start..self.i]).map_err(|_| ())?;
            let n: f64 = s.parse().map_err(|_| ())?;
            Ok(Val::Num(n))
        }
        fn parse_arr(&mut self) -> Result<Val, ()> {
            self.i += 1;
            let mut items = Vec::new();
            loop {
                self.skip_ws();
                if self.i < self.b.len() && self.b[self.i] == b']' {
                    self.i += 1;
                    return Ok(Val::Arr(items));
                }
                items.push(self.parse_val()?);
                self.skip_ws();
                if self.i < self.b.len() && self.b[self.i] == b',' {
                    self.i += 1;
                } else if self.i < self.b.len() && self.b[self.i] == b']' {
                    self.i += 1;
                    return Ok(Val::Arr(items));
                } else {
                    return Err(());
                }
            }
        }
        fn parse_obj(&mut self) -> Result<Val, ()> {
            self.i += 1;
            let mut entries = Vec::new();
            loop {
                self.skip_ws();
                if self.i < self.b.len() && self.b[self.i] == b'}' {
                    self.i += 1;
                    return Ok(Val::Obj(entries));
                }
                let k = self.parse_str()?;
                self.skip_ws();
                if self.i >= self.b.len() || self.b[self.i] != b':' {
                    return Err(());
                }
                self.i += 1;
                let v = self.parse_val()?;
                entries.push((k, v));
                self.skip_ws();
                if self.i < self.b.len() && self.b[self.i] == b',' {
                    self.i += 1;
                } else if self.i < self.b.len() && self.b[self.i] == b'}' {
                    self.i += 1;
                    return Ok(Val::Obj(entries));
                } else {
                    return Err(());
                }
            }
        }
    }

    pub fn parse(src: &str) -> Option<Val> {
        Parser { b: src.as_bytes(), i: 0 }.parse_val().ok()
    }
}

pub fn parse_dacs_json(src: &str) -> Vec<DacProfile> {
    let Some(root) = mini_json::parse(src) else {
        return default_dac_presets();
    };
    let Some(arr) = root.get("dacs").and_then(|v| v.as_arr()) else {
        return default_dac_presets();
    };
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let Some(id) = item.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let Some(name) = item.get("name").and_then(|v| v.as_str()) else {
            continue;
        };
        let v_max = item.get("vMax").and_then(|v| v.as_f64()).unwrap_or(1.0);
        let z_out = item.get("zOut").and_then(|v| v.as_f64()).unwrap_or(0.0);
        let brand = item
            .get("brand")
            .and_then(|v| v.as_str())
            .unwrap_or("")
            .to_string();
        let aliases = item
            .get("aliases")
            .and_then(|v| v.as_arr())
            .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect())
            .unwrap_or_default();
        let has_physical_knob = item
            .get("hasPhysicalKnob")
            .and_then(|v| v.as_bool())
            .unwrap_or(false);
        let knob_instruction = item
            .get("knobInstruction")
            .and_then(|v| v.as_str())
            .map(String::from);
        let r#match = item.get("match").map(|m| DacMatchRule {
            is_built_in: m.get("isBuiltIn").and_then(|v| v.as_bool()),
            macbook_pro_high_z: m.get("macBookProHighZ").and_then(|v| v.as_bool()),
            usb_ids: m
                .get("usbIds")
                .and_then(|v| v.as_arr())
                .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect())
                .unwrap_or_default(),
            usb_vid: m.get("usbVid").and_then(|v| v.as_str()).map(String::from),
            usb_pid: m.get("usbPid").and_then(|v| v.as_str()).map(String::from),
            name_regex: m.get("nameRegex").and_then(|v| v.as_str()).map(String::from),
        });
        let impedance_voltage_tiers = item
            .get("impedanceVoltageTiers")
            .and_then(|v| v.as_arr())
            .map(|a| {
                a.iter()
                    .filter_map(|t| {
                        Some(ImpedanceVoltageTier {
                            min_ohms: t.get("minOhms")?.as_f64()?,
                            max_ohms: t.get("maxOhms")?.as_f64()?,
                            v_max: t.get("vMax")?.as_f64()?,
                        })
                    })
                    .collect()
            });
        out.push(DacProfile {
            id: id.to_string(),
            brand,
            name: name.to_string(),
            aliases,
            r#match,
            has_physical_knob,
            knob_instruction,
            v_max,
            z_out,
            impedance_voltage_tiers,
        });
    }
    if out.is_empty() {
        default_dac_presets()
    } else {
        out
    }
}

pub fn parse_headphones_json(src: &str) -> Vec<HeadphoneProfile> {
    let Some(root) = mini_json::parse(src) else {
        return default_headphone_presets();
    };
    let Some(arr) = root.get("headphones").and_then(|v| v.as_arr()) else {
        return default_headphone_presets();
    };
    let mut out = Vec::with_capacity(arr.len());
    for item in arr {
        let Some(id) = item.get("id").and_then(|v| v.as_str()) else {
            continue;
        };
        let Some(name) = item.get("name").and_then(|v| v.as_str()) else {
            continue;
        };
        let impedance = item.get("impedance").and_then(|v| v.as_f64()).unwrap_or(32.0);
        let sens_unit = match item.get("sensitivityUnit").and_then(|v| v.as_str()) {
            Some("dB/mW") | Some("DbPerMw") => SensitivityUnit::DbPerMw,
            _ => SensitivityUnit::DbPerVrms,
        };
        let sens_val = item
            .get("sensitivityValue")
            .and_then(|v| v.as_f64())
            .unwrap_or(105.0);
        let hp_type = match item.get("type").and_then(|v| v.as_str()) {
            Some("closed-back") => HeadphoneType::ClosedBack,
            Some("iem") => HeadphoneType::Iem,
            Some("on-ear") => HeadphoneType::OnEar,
            _ => HeadphoneType::OpenBack,
        };
        out.push(HeadphoneProfile {
            id: id.to_string(),
            brand: item.get("brand").and_then(|v| v.as_str()).unwrap_or("").to_string(),
            name: name.to_string(),
            aliases: item
                .get("aliases")
                .and_then(|v| v.as_arr())
                .map(|a| a.iter().filter_map(|x| x.as_str().map(String::from)).collect())
                .unwrap_or_default(),
            r#type: hp_type,
            impedance,
            sensitivity_unit: sens_unit,
            sensitivity_value: sens_val,
            cal_offset: item.get("calOffset").and_then(|v| v.as_f64()).unwrap_or(0.0),
            source: item.get("source").and_then(|v| v.as_str()).map(String::from),
        });
    }
    if out.is_empty() {
        default_headphone_presets()
    } else {
        out
    }
}

pub fn load_embedded_dacs() -> Vec<DacProfile> {
    parse_dacs_json(EMBEDDED_DACS_JSON)
}

pub fn load_embedded_headphones() -> Vec<HeadphoneProfile> {
    parse_headphones_json(EMBEDDED_HEADPHONES_JSON)
}

pub fn default_dac_presets() -> Vec<DacProfile> {
    vec![
        DacProfile::simple("fosi_sk02_35_low", "Fosi SK02 (3.5mm Low Gain Max)", 1.80, 0.5),
        DacProfile::simple("fosi_sk02_35_high", "Fosi SK02 (3.5mm High Gain Max)", 3.00, 0.5),
        DacProfile::simple("fosi_sk02_44_low", "Fosi SK02 (4.4mm Low Gain Max)", 3.35, 1.0),
    ]
}

pub fn default_headphone_presets() -> Vec<HeadphoneProfile> {
    vec![
        HeadphoneProfile {
            id: "sennheiser_hd550".to_string(),
            brand: "Sennheiser".to_string(),
            name: "HD 550".to_string(),
            aliases: vec!["hd550".to_string()],
            r#type: HeadphoneType::OpenBack,
            impedance: 150.0,
            sensitivity_unit: SensitivityUnit::DbPerVrms,
            sensitivity_value: 106.7,
            cal_offset: 0.0,
            source: Some("manufacturer".to_string()),
        },
        HeadphoneProfile {
            id: "hifiman_he400se".to_string(),
            brand: "HiFiMAN".to_string(),
            name: "HE400se".to_string(),
            aliases: vec!["he400se".to_string()],
            r#type: HeadphoneType::OpenBack,
            impedance: 32.0,
            sensitivity_unit: SensitivityUnit::DbPerMw,
            sensitivity_value: 91.0,
            cal_offset: 0.0,
            source: Some("manufacturer".to_string()),
        },
        HeadphoneProfile {
            id: "ath_m50x".to_string(),
            brand: "Audio-Technica".to_string(),
            name: "ATH-M50x".to_string(),
            aliases: vec!["m50x".to_string()],
            r#type: HeadphoneType::ClosedBack,
            impedance: 38.0,
            sensitivity_unit: SensitivityUnit::DbPerMw,
            sensitivity_value: 99.0,
            cal_offset: 0.0,
            source: Some("manufacturer".to_string()),
        },
        HeadphoneProfile {
            id: "moondrop_aria2".to_string(),
            brand: "Moondrop".to_string(),
            name: "Aria 2".to_string(),
            aliases: vec!["aria2".to_string()],
            r#type: HeadphoneType::Iem,
            impedance: 33.0,
            sensitivity_unit: SensitivityUnit::DbPerVrms,
            sensitivity_value: 122.0,
            cal_offset: 0.0,
            source: Some("manufacturer".to_string()),
        },
    ]
}

fn match_name_branch(branch: &str, name_low: &str) -> bool {
    let mut b = branch.trim();
    if b.is_empty() {
        return false;
    }
    b = b.trim_start_matches("(?i)");
    // Expand simple wildcards / whitespace tokens for lightweight cross-platform matching
    let normalized = b
        .replace("\\s*", " ")
        .replace("\\.", ".")
        .replace("\\b", "")
        .replace("(solo|2i2)", "2i2")
        .replace("m[24]", "m2")
        .replace("[12]", "1")
        .replace("adi-?2", "adi-2")
        .to_lowercase();
    let parts: Vec<&str> = normalized.split(".*").filter(|s| !s.is_empty()).collect();
    if parts.is_empty() {
        return false;
    }
    let mut pos = 0usize;
    for p in parts {
        let p_clean = p.trim_matches(|c| c == '(' || c == ')');
        if p_clean.is_empty() {
            continue;
        }
        if let Some(found) = name_low[pos..].find(p_clean) {
            pos += found + p_clean.len();
        } else {
            return false;
        }
    }
    true
}

pub fn match_dac_name(pattern: &str, candidate: &str) -> bool {
    let name_low = candidate.to_lowercase();
    let p = pattern.trim_start_matches("(?i)");
    let p_unwrapped = if p.starts_with('(') && p.ends_with(')') && !p[1..p.len() - 1].contains('(') {
        &p[1..p.len() - 1]
    } else {
        p
    };
    for branch in p_unwrapped.split('|') {
        if match_name_branch(branch, &name_low) {
            return true;
        }
    }
    false
}

/// Auto-matches an OS output device against user bindings -> USB VID:PID -> built-in/nameRegex rules.
pub fn match_dac_for_device<'a>(
    device_uid: &str,
    device_name: &str,
    is_built_in: bool,
    is_macbook_pro_high_z: bool,
    usb_vid_pid: Option<&str>,
    user_bindings: &HashMap<String, String>,
    dacs: &'a [DacProfile],
) -> Option<&'a DacProfile> {
    if let Some(bound_id) = user_bindings.get(device_uid) {
        if let Some(d) = dacs.iter().find(|d| d.matches_id(bound_id)) {
            return Some(d);
        }
    }

    if let Some(vid_pid) = usb_vid_pid {
        let vp_low = vid_pid.to_lowercase();
        for dac in dacs {
            if let Some(rule) = &dac.r#match {
                if rule.usb_ids.iter().any(|u| u.to_lowercase() == vp_low) {
                    return Some(dac);
                }
                if let (Some(v), Some(p)) = (&rule.usb_vid, &rule.usb_pid) {
                    if format!("{}:{}", v.to_lowercase(), p.to_lowercase()) == vp_low {
                        return Some(dac);
                    }
                }
            }
        }
    }

    if is_built_in {
        for dac in dacs {
            if let Some(rule) = &dac.r#match {
                if rule.is_built_in == Some(true)
                    && rule.macbook_pro_high_z.unwrap_or(false) == is_macbook_pro_high_z
                {
                    return Some(dac);
                }
            }
        }
    }

    for dac in dacs {
        if let Some(rule) = &dac.r#match {
            if rule.is_built_in == Some(true) && !is_built_in {
                continue;
            }
            if let Some(regex) = &rule.name_regex {
                if match_dac_name(regex, device_name) {
                    return Some(dac);
                }
            }
        }
    }
    None
}

pub fn fuzzy_search_headphones<'a>(
    headphones: &'a [HeadphoneProfile],
    query: &str,
) -> Vec<&'a HeadphoneProfile> {
    let q = query.trim().to_lowercase();
    if q.is_empty() {
        return headphones.iter().collect();
    }
    let tokens: Vec<&str> = q.split_whitespace().collect();
    let mut scored: Vec<(i32, &HeadphoneProfile)> = headphones
        .iter()
        .filter_map(|hp| {
            let full = format!("{} {}", hp.brand, hp.name).to_lowercase();
            let compact: String = full.chars().filter(|c| c.is_alphanumeric()).collect();
            let q_compact: String = q.chars().filter(|c| c.is_alphanumeric()).collect();
            if !tokens.iter().all(|t| full.contains(t) || compact.contains(t))
                && (q_compact.is_empty() || !compact.contains(&q_compact))
            {
                return None;
            }
            let score = if full == q || compact == q_compact {
                100
            } else if hp.name.to_lowercase().starts_with(&q) || full.starts_with(&q) {
                80
            } else {
                50
            };
            Some((score, hp))
        })
        .collect();
    scored.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.name.cmp(&b.1.name)));
    scored.into_iter().map(|(_, hp)| hp).collect()
}

/// Solves full-scale SPL_max from reference SPL measurement:
/// SPL_max,inferred = SPL_ref - L_pink_A_AES17 - MasterGain_dB
#[inline]
pub fn infer_spl_max_from_calibration(
    ref_spl_dba: f64,
    pink_a_dbfs_aes17: f64,
    master_gain_db: f64,
) -> f64 {
    (ref_spl_dba - pink_a_dbfs_aes17 - master_gain_db).clamp(60.0, 160.0)
}

#[no_mangle]
pub extern "C" fn am_spl_infer_max_from_calibration(
    ref_spl_dba: f64,
    pink_a_dbfs_aes17: f64,
    master_gain_db: f64,
) -> f64 {
    infer_spl_max_from_calibration(ref_spl_dba, pink_a_dbfs_aes17, master_gain_db)
}

#[inline]
pub fn vmax_from_power(p_watts: f64, r_load: f64) -> f64 {
    if p_watts <= 0.0 || r_load <= 0.0 {
        return 0.0;
    }
    (p_watts * r_load).sqrt()
}

/// Computes full-scale (`0 dBFS` AES17 sine) absolute acoustic output in dB SPL.
#[inline]
pub fn compute_spl_max(
    v_max: f64,
    z_out: f64,
    z_hp: f64,
    sens_val: f64,
    is_db_per_mw: bool,
    cal_offset: f64,
) -> f64 {
    let safe_zhp = z_hp.max(1.0);
    let safe_zout = z_out.max(0.0);
    let safe_vmax = v_max.max(0.01);

    let s_v = if is_db_per_mw {
        sens_val + 10.0 * (1000.0 / safe_zhp).log10()
    } else {
        sens_val
    };
    let v_actual = safe_vmax * (safe_zhp / (safe_zhp + safe_zout));
    s_v + 20.0 * v_actual.log10() + cal_offset
}

/// Returns master volume dB adjustment needed when switching headphones/DACs so perceived SPL stays safe.
/// Attenuate-only: reduces level cleanly in 0.5 dB steps when switching into higher-sensitivity gear,
/// and never auto-boosts when switching into lower-sensitivity gear.
#[inline]
pub fn equal_spl_master_gain(
    old_master_db: f64,
    old_spl_max: f64,
    new_spl_max: f64,
) -> f64 {
    if new_spl_max <= old_spl_max {
        return old_master_db.clamp(-60.0, 0.0);
    }
    let raw = old_master_db - (new_spl_max - old_spl_max);
    let step_down = (raw * 2.0).floor() * 0.5;
    step_down.clamp(-60.0, 0.0)
}

#[no_mangle]
pub extern "C" fn am_spl_vmax_from_power(p_watts: f64, r_load: f64) -> f64 {
    vmax_from_power(p_watts, r_load)
}

#[no_mangle]
pub extern "C" fn am_spl_compute_max(
    v_max: f64,
    z_out: f64,
    z_hp: f64,
    sens_val: f64,
    is_db_per_mw: bool,
    cal_offset: f64,
) -> f64 {
    compute_spl_max(v_max, z_out, z_hp, sens_val, is_db_per_mw, cal_offset)
}

// MARK: - ISO 226:2003 Equal-Loudness Solver

// 29 standard 1/3-octave frequencies from ISO 226 (20 Hz .. 12500 Hz)
const ISO_FREQS: [f64; 29] = [
    20.0, 25.0, 31.5, 40.0, 50.0, 63.0, 80.0, 100.0, 125.0, 160.0, 200.0, 250.0, 315.0, 400.0,
    500.0, 630.0, 800.0, 1000.0, 1250.0, 1600.0, 2000.0, 2500.0, 3150.0, 4000.0, 5000.0, 6300.0,
    8000.0, 10000.0, 12500.0,
];

const ISO_ALPHA_F: [f64; 29] = [
    0.532, 0.506, 0.480, 0.455, 0.432, 0.409, 0.387, 0.367, 0.349, 0.330, 0.315, 0.301, 0.288,
    0.276, 0.267, 0.259, 0.253, 0.250, 0.246, 0.244, 0.243, 0.243, 0.243, 0.242, 0.242, 0.245,
    0.254, 0.271, 0.301,
];

const ISO_L_U: [f64; 29] = [
    -31.6, -27.2, -23.0, -19.1, -15.9, -13.0, -10.3, -8.1, -6.2, -4.5, -3.1, -2.0, -1.1, -0.4,
    0.0, 0.3, 0.5, 0.0, -2.7, -4.1, -1.0, 1.7, 2.5, 1.2, -2.1, -7.1, -11.2, -10.7, -3.1,
];

const ISO_T_F: [f64; 29] = [
    78.5, 68.7, 59.5, 51.1, 44.0, 37.5, 31.5, 26.5, 22.1, 17.9, 14.4, 11.4, 8.6, 6.2, 4.4, 3.0,
    2.2, 2.4, 3.5, 1.7, -1.3, -4.2, -6.0, -5.4, -1.5, 6.0, 12.6, 13.9, 12.3,
];

fn iso226_at_index(idx: usize, phon: f64) -> f64 {
    let alpha = ISO_ALPHA_F[idx];
    let l_u = ISO_L_U[idx];
    let t_f = ISO_T_F[idx];
    let l_n = phon.clamp(0.0, 100.0);

    let term1 = 4.47e-3 * (10.0f64.powf(0.025 * l_n) - 1.15);
    let term2 = (0.4 * 10.0f64.powf((t_f + l_u) / 10.0 - 9.0)).powf(alpha);
    let a_f = (term1 + term2).max(1e-12);
    (10.0 / alpha) * a_f.log10() - l_u + 94.0
}

pub fn iso226_spl(freq_hz: f64, phon: f64) -> f64 {
    if freq_hz <= ISO_FREQS[0] {
        return iso226_at_index(0, phon);
    }
    let last = ISO_FREQS.len() - 1;
    if freq_hz >= ISO_FREQS[last] {
        return iso226_at_index(last, phon);
    }
    for i in 0..last {
        if freq_hz >= ISO_FREQS[i] && freq_hz <= ISO_FREQS[i + 1] {
            let t = (freq_hz.ln() - ISO_FREQS[i].ln()) / (ISO_FREQS[i + 1].ln() - ISO_FREQS[i].ln());
            let a = iso226_at_index(i, phon);
            let b = iso226_at_index(i + 1, phon);
            return a + t * (b - a);
        }
    }
    phon
}

/// Computes differential Equal-Loudness EQ gain (dB) at `freq_hz` relative to `ref_spl_db` (default 80 phon),
/// normalized to 0 dB at 1 kHz. Strictly flat (`0.0`) when `target_spl >= ref_spl_db`.
pub fn iso226_compensation_db(freq_hz: f64, target_spl: f64, ref_spl_db: f64) -> f64 {
    if target_spl >= ref_spl_db {
        return 0.0;
    }
    let clamped_target = target_spl.max(20.0);
    let diff_f = iso226_spl(freq_hz, clamped_target) - iso226_spl(freq_hz, ref_spl_db);
    let diff_1k = iso226_spl(1000.0, clamped_target) - iso226_spl(1000.0, ref_spl_db);
    (diff_f - diff_1k).clamp(-3.0, 20.0)
}

/// Returns `(sub_shelf_55hz_db, bass_bell_140hz_db, treble_shelf_9000hz_db)` scaled by `strength`.
pub fn compute_loudness_biquad_gains(
    spl_max_db: f64,
    master_gain_db: f64,
    ref_spl_db: f64,
    strength: f32,
) -> (f32, f32, f32) {
    let target_spl = spl_max_db - 14.0 + master_gain_db;
    if target_spl >= ref_spl_db || strength <= 0.001 {
        return (0.0, 0.0, 0.0);
    }
    let str_scale = strength.clamp(0.0, 1.0) as f64;
    // Fitted 3-band approximation matching ISO 226 equal-loudness delta relative to 1 kHz
    let low_full = iso226_compensation_db(55.0, target_spl, ref_spl_db);
    let mid_bass_full = iso226_compensation_db(160.0, target_spl, ref_spl_db);
    let treble_full = iso226_compensation_db(10000.0, target_spl, ref_spl_db);

    let high_shelf = (treble_full * str_scale).clamp(0.0, 10.0) as f32;
    let upper_bass_bell = (mid_bass_full * str_scale).clamp(0.0, 12.0) as f32;
    // Low-shelf stacks atop the upper-bass bell so total 55 Hz gain matches `low_full * str_scale`
    let sub_shelf = ((low_full - mid_bass_full * 0.45) * str_scale).clamp(0.0, 14.0) as f32;
    (sub_shelf, upper_bass_bell, high_shelf)
}

// MARK: - IEC 61672-1 A-Weighting Filter & AES17 / WHO-ITU SPL Monitor

#[derive(Clone, Copy)]
struct F64Biquad {
    b0: f64,
    b1: f64,
    b2: f64,
    a1: f64,
    a2: f64,
    z1_l: f64,
    z2_l: f64,
    z1_r: f64,
    z2_r: f64,
}

impl F64Biquad {
    fn from_coeffs(b0: f64, b1: f64, b2: f64, a0: f64, a1: f64, a2: f64) -> Self {
        Self {
            b0: b0 / a0,
            b1: b1 / a0,
            b2: b2 / a0,
            a1: a1 / a0,
            a2: a2 / a0,
            z1_l: 0.0,
            z2_l: 0.0,
            z1_r: 0.0,
            z2_r: 0.0,
        }
    }

    fn reset(&mut self) {
        self.z1_l = 0.0;
        self.z2_l = 0.0;
        self.z1_r = 0.0;
        self.z2_r = 0.0;
    }

    #[inline(always)]
    fn process_stereo(&mut self, l: f64, r: f64) -> (f64, f64) {
        let out_l = self.b0 * l + self.z1_l;
        self.z1_l = self.b1 * l - self.a1 * out_l + self.z2_l;
        self.z2_l = self.b2 * l - self.a2 * out_l;

        let out_r = self.b0 * r + self.z1_r;
        self.z1_r = self.b1 * r - self.a1 * out_r + self.z2_r;
        self.z2_r = self.b2 * r - self.a2 * out_r;
        (out_l, out_r)
    }

    fn magnitude_at(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        let w = 2.0 * PI * freq_hz / sample_rate;
        let cos_w = w.cos();
        let sin_w = w.sin();
        let cos_2w = (2.0 * w).cos();
        let sin_2w = (2.0 * w).sin();

        let num_re = self.b0 + self.b1 * cos_w + self.b2 * cos_2w;
        let num_im = -self.b1 * sin_w - self.b2 * sin_2w;
        let den_re = 1.0 + self.a1 * cos_w + self.a2 * cos_2w;
        let den_im = -self.a1 * sin_w - self.a2 * sin_2w;

        let num_mag = (num_re * num_re + num_im * num_im).sqrt();
        let den_mag = (den_re * den_re + den_im * den_im).sqrt().max(1e-18);
        num_mag / den_mag
    }
}

pub struct AWeightingFilter {
    sec1: F64Biquad,
    sec2: F64Biquad,
    sec3: F64Biquad,
}

impl AWeightingFilter {
    /// Exact IEC 61672-1 bilinear-transformed 6th-order A-weighting cascade normalized to 0 dB at 1 kHz.
    pub fn new(sample_rate: f64) -> Self {
        let fs = sample_rate.max(8_000.0);
        let k = 2.0 * fs;

        let w1 = 2.0 * PI * 20.598997;
        let w2 = 2.0 * PI * 107.65265;
        let w3 = 2.0 * PI * 737.86223;
        let w4 = 2.0 * PI * 12194.217;

        // Sec 1: double high-pass pole w1 -> (K*(1 - z^-1) / ((K + w1) + (w1 - K)z^-1))^2
        let a0_1 = (k + w1) * (k + w1);
        let a1_1 = 2.0 * (w1 * w1 - k * k);
        let a2_1 = (k - w1) * (k - w1);
        let sec1 = F64Biquad::from_coeffs(k * k, -2.0 * k * k, k * k, a0_1, a1_1, a2_1);

        // Sec 2: high-pass poles w2, w3
        let a0_2 = (k + w2) * (k + w3);
        let a1_2 = (w2 - k) * (k + w3) + (k + w2) * (w3 - k);
        let a2_2 = (w2 - k) * (w3 - k);
        let sec2 = F64Biquad::from_coeffs(k * k, -2.0 * k * k, k * k, a0_2, a1_2, a2_2);

        // Sec 3: low-pass double pole w4 -> (w4*(1 + z^-1) / ((K + w4) + (w4 - K)z^-1))^2
        let a0_3 = (k + w4) * (k + w4);
        let a1_3 = 2.0 * (w4 * w4 - k * k);
        let a2_3 = (k - w4) * (k - w4);
        let mut sec3 = F64Biquad::from_coeffs(w4 * w4, 2.0 * w4 * w4, w4 * w4, a0_3, a1_3, a2_3);

        // Normalize total magnitude to exact 0.000 dB at 1000 Hz
        let mag_1k = sec1.magnitude_at(1000.0, fs)
            * sec2.magnitude_at(1000.0, fs)
            * sec3.magnitude_at(1000.0, fs);
        if mag_1k > 1e-12 {
            let norm = 1.0 / mag_1k;
            sec3.b0 *= norm;
            sec3.b1 *= norm;
            sec3.b2 *= norm;
        }

        Self { sec1, sec2, sec3 }
    }

    pub fn reset(&mut self) {
        self.sec1.reset();
        self.sec2.reset();
        self.sec3.reset();
    }

    #[inline(always)]
    pub fn process_stereo(&mut self, l: f64, r: f64) -> (f64, f64) {
        let (l1, r1) = self.sec1.process_stereo(l, r);
        let (l2, r2) = self.sec2.process_stereo(l1, r1);
        self.sec3.process_stereo(l2, r2)
    }

    pub fn magnitude_db_at(&self, freq_hz: f64, sample_rate: f64) -> f64 {
        let m = self.sec1.magnitude_at(freq_hz, sample_rate)
            * self.sec2.magnitude_at(freq_hz, sample_rate)
            * self.sec3.magnitude_at(freq_hz, sample_rate);
        20.0 * m.max(1e-12).log10()
    }
}

pub struct SplMeter {
    sample_rate: f64,
    a_filter: AWeightingFilter,
    fast_coeff: f64,
    short_coeff: f64,

    fast_ms_a_l: f64,
    fast_ms_a_r: f64,
    fast_ms_z_l: f64,
    fast_ms_z_r: f64,

    short_ms_a_l: f64,
    short_ms_a_r: f64,
    short_ms_z_l: f64,
    short_ms_z_r: f64,

    pub dose_percent: f64,
}

impl SplMeter {
    const AES17_SINE_OFFSET_DB: f64 = 3.010299956639812;
    // WHO-ITU 80 dBA 40h/week daily budget = 40/7 hours = 20571.428571 seconds
    const WHO_80DBA_BUDGET_SECS: f64 = 20571.428571428572;

    pub fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        Self {
            sample_rate: sr,
            a_filter: AWeightingFilter::new(sr),
            fast_coeff: (-1.0 / (0.125 * sr)).exp(),
            short_coeff: (-1.0 / (1.0 * sr)).exp(),
            fast_ms_a_l: 0.0,
            fast_ms_a_r: 0.0,
            fast_ms_z_l: 0.0,
            fast_ms_z_r: 0.0,
            short_ms_a_l: 0.0,
            short_ms_a_r: 0.0,
            short_ms_z_l: 0.0,
            short_ms_z_r: 0.0,
            dose_percent: 0.0,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        let sr = sample_rate.max(8_000.0);
        if (sr - self.sample_rate).abs() > 1.0 {
            self.sample_rate = sr;
            self.a_filter = AWeightingFilter::new(sr);
            self.fast_coeff = (-1.0 / (0.125 * sr)).exp();
            self.short_coeff = (-1.0 / (1.0 * sr)).exp();
        }
    }

    pub fn reset(&mut self) {
        self.a_filter.reset();
        self.fast_ms_a_l = 0.0;
        self.fast_ms_a_r = 0.0;
        self.fast_ms_z_l = 0.0;
        self.fast_ms_z_r = 0.0;
        self.short_ms_a_l = 0.0;
        self.short_ms_a_r = 0.0;
        self.short_ms_z_l = 0.0;
        self.short_ms_z_r = 0.0;
    }

    #[inline]
    fn ms_to_spl(ms: f64, spl_max_db: f64) -> f32 {
        let dbfs_aes17 = 10.0 * (ms + 1e-24).log10() + Self::AES17_SINE_OFFSET_DB;
        (spl_max_db + dbfs_aes17).max(0.0) as f32
    }

    pub fn process_block(
        &mut self,
        samples: &[f32],
        frame_count: usize,
        spl_max_db: f64,
        limiter_gr_db: f32,
        target_spl_db: f32,
    ) -> AmSplTelemetry {
        let fc = self.fast_coeff;
        let fc1 = 1.0 - fc;
        let sc = self.short_coeff;
        let sc1 = 1.0 - sc;

        for f in 0..frame_count {
            let l = samples[f * 2] as f64;
            let r = samples[f * 2 + 1] as f64;
            let (al, ar) = self.a_filter.process_stereo(l, r);

            let lz2 = l * l;
            let rz2 = r * r;
            let la2 = al * al;
            let ra2 = ar * ar;

            self.fast_ms_z_l = fc * self.fast_ms_z_l + fc1 * lz2;
            self.fast_ms_z_r = fc * self.fast_ms_z_r + fc1 * rz2;
            self.fast_ms_a_l = fc * self.fast_ms_a_l + fc1 * la2;
            self.fast_ms_a_r = fc * self.fast_ms_a_r + fc1 * ra2;

            self.short_ms_z_l = sc * self.short_ms_z_l + sc1 * lz2;
            self.short_ms_z_r = sc * self.short_ms_z_r + sc1 * rz2;
            self.short_ms_a_l = sc * self.short_ms_a_l + sc1 * la2;
            self.short_ms_a_r = sc * self.short_ms_a_r + sc1 * ra2;
        }

        let fast_a = self.fast_ms_a_l.max(self.fast_ms_a_r);
        let fast_z = self.fast_ms_z_l.max(self.fast_ms_z_r);
        let short_a = self.short_ms_a_l.max(self.short_ms_a_r);
        let short_z = self.short_ms_z_l.max(self.short_ms_z_r);

        let fast_dba = Self::ms_to_spl(fast_a, spl_max_db);
        if (fast_dba as f64) >= 80.0 && frame_count > 0 {
            let dt = (frame_count as f64) / self.sample_rate;
            let allowed_secs = Self::WHO_80DBA_BUDGET_SECS
                * 2.0f64.powf((80.0 - (fast_dba as f64)) / 3.0);
            self.dose_percent = (self.dose_percent + (dt / allowed_secs.max(0.1)) * 100.0).min(999.0);
        }

        AmSplTelemetry {
            short_term_dba: Self::ms_to_spl(short_a, spl_max_db),
            short_term_unweighted: Self::ms_to_spl(short_z, spl_max_db),
            fast_peak_dba: fast_dba,
            fast_peak_unweighted: Self::ms_to_spl(fast_z, spl_max_db),
            limiter_gr_db,
            dose_percent: self.dose_percent,
            spl_max_db: spl_max_db as f32,
            target_spl_db,
            loudness_bass_db: 0.0,
            pink_noise_a_dbfs: -16.2,
        }
    }
}

// MARK: - 4 ms Lookahead Brickwall Safety Limiter (Zero-Allocation)

const LIMITER_MAX_DELAY: usize = 1024;

pub struct LookaheadBrickwallLimiter {
    delay_l: Vec<f32>,
    delay_r: Vec<f32>,
    write_idx: usize,
    lookahead_frames: usize,

    // Pre-allocated monotonic deque storing `(sample_index, peak_abs)`
    deque_idx: Vec<u64>,
    deque_val: Vec<f32>,
    dq_head: usize,
    dq_len: usize,
    sample_counter: u64,

    env_gain: f32,
    release_coeff: f32,
    pub last_gr_db: f32,
}

impl LookaheadBrickwallLimiter {
    pub fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        let la = ((0.004 * sr).round() as usize).clamp(16, LIMITER_MAX_DELAY - 2);
        Self {
            delay_l: vec![0.0; LIMITER_MAX_DELAY],
            delay_r: vec![0.0; LIMITER_MAX_DELAY],
            write_idx: 0,
            lookahead_frames: la,
            deque_idx: vec![0; LIMITER_MAX_DELAY],
            deque_val: vec![0.0; LIMITER_MAX_DELAY],
            dq_head: 0,
            dq_len: 0,
            sample_counter: 0,
            env_gain: 1.0,
            release_coeff: (-1.0 / (0.060 * (sr as f32))).exp(),
            last_gr_db: 0.0,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        let sr = sample_rate.max(8_000.0);
        self.lookahead_frames = ((0.004 * sr).round() as usize).clamp(16, LIMITER_MAX_DELAY - 2);
        self.release_coeff = (-1.0 / (0.060 * (sr as f32))).exp();
    }

    pub fn reset(&mut self) {
        self.delay_l.fill(0.0);
        self.delay_r.fill(0.0);
        self.write_idx = 0;
        self.dq_head = 0;
        self.dq_len = 0;
        self.sample_counter = 0;
        self.env_gain = 1.0;
        self.last_gr_db = 0.0;
    }

    /// 100% transparent (`0 dB GR`) below threshold; hard brickwall cap at `threshold` above.
    pub fn process_stereo_interleaved(
        &mut self,
        samples: &mut [f32],
        frame_count: usize,
        threshold: f32,
    ) {
        let thresh = threshold.clamp(0.0001, 0.995);
        let la = self.lookahead_frames;
        let atk_step = 1.0 / (la as f32);
        let mut min_gain = 1.0f32;

        for f in 0..frame_count {
            let idx = f * 2;
            let in_l = if samples[idx].is_finite() { samples[idx] } else { 0.0 };
            let in_r = if samples[idx + 1].is_finite() { samples[idx + 1] } else { 0.0 };

            // Evict entries older than lookahead window BEFORE pushing so dq_len stays strictly < LIMITER_MAX_DELAY
            let cur_pos = self.sample_counter;
            self.sample_counter += 1;
            while self.dq_len > 0 && cur_pos.saturating_sub(self.deque_idx[self.dq_head]) > la as u64 {
                self.dq_head = (self.dq_head + 1) % LIMITER_MAX_DELAY;
                self.dq_len -= 1;
            }

            let in_peak = in_l.abs().max(in_r.abs());
            while self.dq_len > 0 {
                let tail_slot = (self.dq_head + self.dq_len - 1) % LIMITER_MAX_DELAY;
                if self.deque_val[tail_slot] <= in_peak {
                    self.dq_len -= 1;
                } else {
                    break;
                }
            }
            let insert_slot = (self.dq_head + self.dq_len) % LIMITER_MAX_DELAY;
            self.deque_idx[insert_slot] = cur_pos;
            self.deque_val[insert_slot] = in_peak;
            self.dq_len += 1;

            let window_peak = self.deque_val[self.dq_head];
            let req_gain = if window_peak > thresh {
                (thresh / window_peak).min(1.0)
            } else {
                1.0
            };

            if req_gain < self.env_gain {
                // Ramp smoothly downward so attenuation completes within lookahead frames
                self.env_gain = (self.env_gain - atk_step).max(req_gain);
            } else {
                self.env_gain = self.release_coeff * self.env_gain + (1.0 - self.release_coeff) * req_gain;
            }
            if req_gain >= 0.9999 && self.env_gain > 0.9999 {
                self.env_gain = 1.0;
            }

            // Delay line write & delayed read
            self.delay_l[self.write_idx] = in_l;
            self.delay_r[self.write_idx] = in_r;
            let read_idx = (self.write_idx + LIMITER_MAX_DELAY - la) % LIMITER_MAX_DELAY;
            let delayed_l = self.delay_l[read_idx];
            let delayed_r = self.delay_r[read_idx];
            self.write_idx = (self.write_idx + 1) % LIMITER_MAX_DELAY;

            // Immediate hard brickwall safety clamp if a transient still touches delayed peak
            let delayed_peak = delayed_l.abs().max(delayed_r.abs());
            let mut applied_gain = self.env_gain;
            if delayed_peak * applied_gain > thresh {
                applied_gain = thresh / delayed_peak;
                self.env_gain = self.env_gain.min(applied_gain);
            }
            min_gain = min_gain.min(applied_gain);

            samples[idx] = (delayed_l * applied_gain).clamp(-thresh, thresh);
            samples[idx + 1] = (delayed_r * applied_gain).clamp(-thresh, thresh);
        }

        self.last_gr_db = if min_gain < 0.9999 {
            20.0 * min_gain.max(1e-6).log10()
        } else {
            0.0
        };
    }
}

// MARK: - Casual-Only Ultra-Slow Loudness Leveler (AGC)

pub struct SlowCasualAgc {
    env_ms: f64,
    cur_gain: f32,
    atk_coeff: f64,
    rel_coeff: f64,
    gain_smooth: f32,
}

impl SlowCasualAgc {
    const TARGET_RMS_LINEAR: f64 = 0.158489319; // -16.0 dBFS
    const NOISE_GATE_MS: f64 = 3.16227766e-5;   // (-45 dBFS)^2

    pub fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        Self {
            env_ms: Self::TARGET_RMS_LINEAR * Self::TARGET_RMS_LINEAR,
            cur_gain: 1.0,
            atk_coeff: (-1.0 / (1.5 * sr)).exp(),
            rel_coeff: (-1.0 / (3.5 * sr)).exp(),
            gain_smooth: 0.9995,
        }
    }

    pub fn reset(&mut self) {
        self.env_ms = Self::TARGET_RMS_LINEAR * Self::TARGET_RMS_LINEAR;
        self.cur_gain = 1.0;
    }

    pub fn process_stereo_interleaved(&mut self, samples: &mut [f32], frame_count: usize) {
        let one_minus_smooth = 1.0 - self.gain_smooth;
        for f in 0..frame_count {
            let idx = f * 2;
            let l = samples[idx] as f64;
            let r = samples[idx + 1] as f64;
            let ms = 0.5 * (l * l + r * r);

            if ms > Self::NOISE_GATE_MS {
                let c = if ms > self.env_ms { self.atk_coeff } else { self.rel_coeff };
                self.env_ms = c * self.env_ms + (1.0 - c) * ms;
                let rms = self.env_ms.sqrt().max(1e-6);
                let target = (Self::TARGET_RMS_LINEAR / rms).clamp(0.251, 1.995) as f32; // -12dB..+6dB
                self.cur_gain = self.cur_gain * self.gain_smooth + target * one_minus_smooth;
            }
            samples[idx] *= self.cur_gain;
            samples[idx + 1] *= self.cur_gain;
        }
    }
}

// MARK: - Calibrated Stereo Pink Noise Reference Generator (Zero-Allocation)

pub struct PinkNoiseGenerator {
    enabled: bool,
    target_dbfs_aes17: f64,
    rng_l: u64,
    rng_r: u64,
    b_l: [f64; 7],
    b_r: [f64; 7],
    fade_gain: f64,
    fade_step: f64,
    sample_rate: f64,
    a_filter: AWeightingFilter,
    measured_a_ms: f64,
    measured_raw_ms: f64,
    pub last_a_dbfs: f64,
}

impl PinkNoiseGenerator {
    const KELLET_UNITY_RMS_SCALE: f64 = 0.0952;

    pub fn new(sample_rate: f64) -> Self {
        let sr = sample_rate.max(8_000.0);
        Self {
            enabled: false,
            target_dbfs_aes17: -14.0,
            rng_l: 0x9E37_79B9_7F4A_7C15,
            rng_r: 0xBF58_476D_1CE4_E5B9,
            b_l: [0.0; 7],
            b_r: [0.0; 7],
            fade_gain: 0.0,
            fade_step: 1.0 / (0.040 * sr),
            sample_rate: sr,
            a_filter: AWeightingFilter::new(sr),
            measured_a_ms: 0.015,
            measured_raw_ms: 0.020,
            last_a_dbfs: -16.2,
        }
    }

    pub fn set_sample_rate(&mut self, sample_rate: f64) {
        let sr = sample_rate.max(8_000.0);
        if (sr - self.sample_rate).abs() > 1.0 {
            self.sample_rate = sr;
            self.fade_step = 1.0 / (0.040 * sr);
            self.a_filter = AWeightingFilter::new(sr);
        }
    }

    pub fn set_enabled(&mut self, enabled: bool, target_dbfs_aes17: f32) {
        self.enabled = enabled;
        self.target_dbfs_aes17 = (target_dbfs_aes17 as f64).clamp(-40.0, -3.0);
    }

    pub fn is_active(&self) -> bool {
        self.enabled || self.fade_gain > 1e-4
    }

    #[inline(always)]
    fn next_white(state: &mut u64) -> f64 {
        let mut x = *state;
        x ^= x >> 12;
        x ^= x << 25;
        x ^= x >> 27;
        *state = x;
        let z = x.wrapping_mul(0x2545_F491_4F6C_DD1D);
        let unit = ((z >> 11) as f64) * (1.0 / ((1u64 << 53) as f64));
        unit * 2.0 - 1.0
    }

    #[inline(always)]
    fn kellet_step(b: &mut [f64; 7], w: f64) -> f64 {
        b[0] = 0.99886 * b[0] + w * 0.0555179;
        b[1] = 0.99332 * b[1] + w * 0.0750759;
        b[2] = 0.96900 * b[2] + w * 0.1538520;
        b[3] = 0.86650 * b[3] + w * 0.3104856;
        b[4] = 0.55000 * b[4] + w * 0.5329522;
        b[5] = -0.7616 * b[5] - w * 0.0168980;
        let pink = b[0] + b[1] + b[2] + b[3] + b[4] + b[5] + b[6] + w * 0.5362;
        b[6] = w * 0.115926;
        pink * Self::KELLET_UNITY_RMS_SCALE
    }

    pub fn process_stereo_interleaved(&mut self, samples: &mut [f32], frame_count: usize) {
        let desired_rms = std::f64::consts::FRAC_1_SQRT_2 * 10.0f64.powf(self.target_dbfs_aes17 / 20.0);
        // Self-normalizing gain tracks raw pink noise RMS so spectral density & RMS stay exact across any sample rate
        let norm = (desired_rms / self.measured_raw_ms.sqrt().max(0.05)).clamp(0.1, 4.0);
        let ema = (-1.0 / (0.25 * self.sample_rate)).exp();
        let ema1 = 1.0 - ema;

        for f in 0..frame_count {
            if self.enabled {
                self.fade_gain = (self.fade_gain + self.fade_step).min(1.0);
            } else {
                self.fade_gain = (self.fade_gain - self.fade_step).max(0.0);
            }

            let raw_l = Self::kellet_step(&mut self.b_l, Self::next_white(&mut self.rng_l));
            let raw_r = Self::kellet_step(&mut self.b_r, Self::next_white(&mut self.rng_r));
            self.measured_raw_ms = ema * self.measured_raw_ms + ema1 * (0.5 * (raw_l * raw_l + raw_r * raw_r));

            let cal_l = (raw_l * norm).clamp(-0.98, 0.98);
            let cal_r = (raw_r * norm).clamp(-0.98, 0.98);
            let (al, ar) = self.a_filter.process_stereo(cal_l, cal_r);
            self.measured_a_ms = ema * self.measured_a_ms + ema1 * (0.5 * (al * al + ar * ar));

            let out_g = self.fade_gain;
            let idx = f * 2;
            samples[idx] = (cal_l * out_g) as f32;
            samples[idx + 1] = (cal_r * out_g) as f32;
        }

        let a_rms = self.measured_a_ms.sqrt().max(1e-12);
        self.last_a_dbfs = 20.0 * a_rms.log10() + 3.0103;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_equipment_spl_max_and_equal_spl_offset() {
        // Fosi SK02 (3.5mm Low = 1.80 Vrms, Zout = 0.5 ohm)
        let hd550 = compute_spl_max(1.80, 0.5, 150.0, 106.7, false, 0.0);
        assert!((hd550 - 111.777).abs() < 0.05, "HD 550 SPL_max: {}", hd550);

        let he400se = compute_spl_max(1.80, 0.5, 32.0, 91.0, true, 0.0);
        assert!((he400se - 110.919).abs() < 0.05, "HE400se SPL_max: {}", he400se);

        let m50x = compute_spl_max(1.80, 0.5, 38.0, 99.0, true, 0.0);
        assert!((m50x - 118.194).abs() < 0.05, "M50x SPL_max: {}", m50x);

        let aria2 = compute_spl_max(1.80, 0.5, 33.0, 122.0, false, 0.0);
        assert!((aria2 - 126.975).abs() < 0.05, "Aria 2 SPL_max: {}", aria2);

        // Equal-SPL compensation switching HD 550 -> Aria 2 at -15.0 dB drops ~15.2 dB safely
        let compensated = equal_spl_master_gain(-15.0, hd550, aria2);
        assert!((compensated - (-30.5)).abs() < 0.01, "compensated gain: {}", compensated);

        // Reverse switch Aria 2 -> HD 550 must NEVER auto-boost upward
        let reverse = equal_spl_master_gain(-30.5, aria2, hd550);
        assert_eq!(reverse, -30.5, "reverse switch must not increase master gain");
    }

    #[test]
    fn test_lookahead_limiter_high_sample_rate_monotonic_decreasing() {
        for sr in [192_000.0f64, 384_000.0f64] {
            let mut lim = LookaheadBrickwallLimiter::new(sr);
            let thresh = 0.20f32;
            let n = 4096;
            let mut buf = vec![0.0f32; n * 2];
            for f in 0..n {
                // Strictly monotonically decreasing amplitudes never pop the deque tail
                let peak = 0.95 - (f as f32) * (0.75 / n as f32);
                buf[f * 2] = peak;
                buf[f * 2 + 1] = -peak;
            }
            lim.process_stereo_interleaved(&mut buf, n, thresh);
            assert!(lim.dq_len <= lim.lookahead_frames + 1);
            for s in buf {
                assert!(s.abs() <= thresh + 1e-6, "Sample leaked at {} Hz: {}", sr, s);
            }
        }
    }

    #[test]
    fn test_iec_61672_a_weighting_and_aes17_spl_meter() {
        let sr = 48_000.0;
        let filter = AWeightingFilter::new(sr);
        assert!(filter.magnitude_db_at(1000.0, sr).abs() < 0.05);
        assert!((filter.magnitude_db_at(100.0, sr) - (-19.14)).abs() < 0.5);
        assert!((filter.magnitude_db_at(4000.0, sr) - 0.96).abs() < 0.5);

        // Full-scale 1 kHz sine wave (peak 1.0, RMS 0.7071) must read SPL_max +- 0.25 dBA
        let mut meter = SplMeter::new(sr);
        let spl_max = 111.78;
        let frames = 48_000 * 6; // 6s settles 1s EMA
        let mut buf = vec![0.0f32; frames * 2];
        for i in 0..frames {
            let s = (2.0 * PI * 1000.0 * (i as f64) / sr).sin() as f32;
            buf[i * 2] = s;
            buf[i * 2 + 1] = s;
        }
        let tel = meter.process_block(&buf, frames, spl_max, 0.0, 80.0);
        assert!(
            (tel.short_term_dba as f64 - spl_max).abs() < 0.3,
            "0 dBFS 1kHz sine should read SPL_max ({}), got {}",
            spl_max,
            tel.short_term_dba
        );
    }

    #[test]
    fn test_iso_226_loudness_curve_and_bypass() {
        assert!((iso226_spl(1000.0, 80.0) - 80.0).abs() < 0.15);
        assert!((iso226_spl(1000.0, 40.0) - 40.0).abs() < 0.15);

        // Flat above or equal to Ref 80 dB
        assert_eq!(iso226_compensation_db(55.0, 82.0, 80.0), 0.0);
        // Strong bass boost at quiet 60 dB listening
        let boost_55 = iso226_compensation_db(55.0, 60.0, 80.0);
        assert!(boost_55 > 6.0 && boost_55 < 16.0, "55Hz @ 60dB boost: {}", boost_55);
    }

    #[test]
    fn test_lookahead_brickwall_limiter_transparent_below_and_hard_above() {
        let mut lim = LookaheadBrickwallLimiter::new(48_000.0);
        let thresh = 0.25f32; // -12 dBFS

        // Normal signal well below ceiling -> 0 dB gain reduction after lookahead
        let mut quiet = vec![0.08f32; 512 * 2];
        lim.process_stereo_interleaved(&mut quiet, 512, thresh);
        assert_eq!(lim.last_gr_db, 0.0);
        assert!((quiet[400 * 2] - 0.08).abs() < 1e-6);

        // Sudden +12 dB spike burst -> hard clamped strictly <= thresh
        let mut spike = vec![4.0f32; 512 * 2];
        lim.process_stereo_interleaved(&mut spike, 512, thresh);
        assert!(lim.last_gr_db < -10.0);
        for s in spike {
            assert!(s.abs() <= thresh + 1e-6, "Sample leaked past brickwall ceiling: {}", s);
        }
    }

    #[test]
    fn test_who_3db_dose_exchange_rate() {
        let mut m80 = SplMeter::new(48_000.0);
        let mut m83 = SplMeter::new(48_000.0);
        let mut buf = vec![0.0f32; 48_000 * 2];
        for i in 0..48_000 {
            let s = (2.0 * PI * 1000.0 * (i as f64) / 48_000.0).sin() as f32;
            buf[i * 2] = s;
            buf[i * 2 + 1] = s;
        }
        // Settle both meters for 5s then measure 5s rate difference (3 dB = 2x dose rate)
        for _ in 0..5 {
            m80.process_block(&buf, 48_000, 80.5, 0.0, 80.5);
            m83.process_block(&buf, 48_000, 83.5, 0.0, 83.5);
        }
        let prev80 = m80.dose_percent;
        let prev83 = m83.dose_percent;
        for _ in 0..5 {
            m80.process_block(&buf, 48_000, 80.5, 0.0, 80.5);
            m83.process_block(&buf, 48_000, 83.5, 0.0, 83.5);
        }
        let d80 = m80.dose_percent - prev80;
        let d83 = m83.dose_percent - prev83;
        assert!((d83 / d80 - 2.0).abs() < 0.15, "WHO 3 dB rule ratio: d83/d80 = {}", d83 / d80);
    }

    #[test]
    fn test_embedded_gear_db_mbp_tiers_auto_match_and_calibration() {
        let dacs = load_embedded_dacs();
        let hps = load_embedded_headphones();
        assert!(dacs.len() >= 30, "Expected >= 30 embedded DACs, got {}", dacs.len());
        assert!(hps.len() >= 200, "Expected >= 200 embedded Headphones, got {}", hps.len());

        // Legacy alias compatibility
        let mbp = dacs.iter().find(|d| d.id == "apple_mbp_2021_35").unwrap();
        let hd550 = hps.iter().find(|h| h.matches_id("hd550")).unwrap();
        let aria2 = hps.iter().find(|h| h.matches_id("aria2")).unwrap();
        assert_eq!(mbp.effective_v_max(aria2.impedance), 1.25);
        assert_eq!(mbp.effective_v_max(hd550.impedance), 3.00);

        // Auto-match priority: VID:PID over nameRegex, user binding overrides all
        let empty = HashMap::new();
        let matched_sk02 = match_dac_for_device(
            "usb-sk02",
            "Unknown USB Audio",
            false,
            false,
            Some("0x152a:0x889b"),
            &empty,
            &dacs,
        )
        .unwrap();
        assert_eq!(matched_sk02.id, "fosi_sk02_35_low");

        let mut bindings = HashMap::new();
        bindings.insert("usb-sk02".to_string(), "fosi_sk02_44_low".to_string());
        let bound_sk02 = match_dac_for_device(
            "usb-sk02",
            "Fosi Audio SK02",
            false,
            false,
            Some("0x152a:0x889b"),
            &bindings,
            &dacs,
        )
        .unwrap();
        assert_eq!(bound_sk02.id, "fosi_sk02_44_low");

        // Pink noise AES17 level & guided calibration round-trip (< 0.1 dB error)
        let mut gen = PinkNoiseGenerator::new(48_000.0);
        gen.set_enabled(true, -14.0);
        let mut block = vec![0.0f32; 48_000 * 2];
        for _ in 0..4 {
            gen.process_stereo_interleaved(&mut block, 48_000);
        }
        assert!(
            gen.last_a_dbfs > -19.0 && gen.last_a_dbfs < -13.0,
            "Unexpected pink noise A-weighted AES17 level: {}",
            gen.last_a_dbfs
        );
        let true_spl_max = 99.4;
        let master_db = -12.0;
        let measured_ref_dba = true_spl_max + gen.last_a_dbfs + master_db;
        let inferred = infer_spl_max_from_calibration(measured_ref_dba, gen.last_a_dbfs, master_db);
        assert!(
            (inferred - true_spl_max).abs() < 0.05,
            "Calibration round-trip error too large: {} vs {}",
            inferred,
            true_spl_max
        );
    }
}
