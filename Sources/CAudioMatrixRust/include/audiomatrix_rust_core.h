#ifndef AUDIOMATRIX_RUST_CORE_H
#define AUDIOMATRIX_RUST_CORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct AmDspEngine AmDspEngine;
typedef struct AmRingBuffer AmRingBuffer;

typedef struct AmSplTelemetry {
    float short_term_dba;
    float short_term_unweighted;
    float fast_peak_dba;
    float fast_peak_unweighted;
    float limiter_gr_db;
    double dose_percent;
    float spl_max_db;
    float target_spl_db;
    float loudness_bass_db;
    float pink_noise_a_dbfs;
} AmSplTelemetry;

const char *am_core_version(void);
const char *am_platform_backend_name(void);
const char *am_gear_embedded_dacs_json(void);
const char *am_gear_embedded_headphones_json(void);

double am_spl_vmax_from_power(double p_watts, double r_load);
double am_spl_compute_max(
    double v_max,
    double z_out,
    double z_hp,
    double sens_val,
    bool is_db_per_mw,
    double cal_offset
);
double am_spl_infer_max_from_calibration(
    double ref_spl_dba,
    double pink_a_dbfs_aes17,
    double master_gain_db
);

AmDspEngine *am_dsp_create(double sample_rate);
void am_dsp_destroy(AmDspEngine *ptr);
void am_dsp_reset(AmDspEngine *ptr);
void am_dsp_configure(
    AmDspEngine *ptr,
    double sample_rate,
    bool enabled,
    float crossfeed,
    float room,
    float bass_db,
    float mid_db,
    float treble_db,
    bool limiter_enabled
);
void am_dsp_configure_spl(
    AmDspEngine *ptr,
    bool spl_mode_enabled,
    bool mixing_bypass,
    double spl_max_db,
    float master_gain_db,
    double spl_ceiling_db,
    bool loudness_enabled,
    float loudness_strength,
    double ref_spl_db,
    bool casual_agc_enabled
);
void am_dsp_process_stereo_interleaved(
    AmDspEngine *ptr,
    float *samples,
    size_t frame_count
);
void am_dsp_process_dual_bus(
    AmDspEngine *ptr,
    float *casual_samples,
    const float *daw_samples,
    bool has_daw,
    size_t frame_count
);
void am_dsp_get_telemetry(const AmDspEngine *ptr, AmSplTelemetry *out_telemetry);
void am_dsp_set_dose_percent(AmDspEngine *ptr, double dose_percent);
void am_dsp_set_pink_noise(AmDspEngine *ptr, bool enabled, float target_dbfs_aes17);

AmRingBuffer *am_ring_create(size_t capacity_frames);
void am_ring_destroy(AmRingBuffer *ptr);
void am_ring_reset(AmRingBuffer *ptr);
size_t am_ring_available_frames(const AmRingBuffer *ptr);
size_t am_ring_write(const AmRingBuffer *ptr, const float *src, size_t frame_count);
size_t am_ring_read(const AmRingBuffer *ptr, float *dst, size_t frame_count);
size_t am_ring_trim_to(const AmRingBuffer *ptr, size_t max_frames, size_t target_frames);

void am_wav_write_header(
    uint32_t sample_rate,
    uint16_t channels,
    uint32_t data_byte_size,
    uint8_t *out_44_bytes
);

size_t am_osc_slugify(const char *input, char *out_buf, size_t out_cap);

#ifdef __cplusplus
}
#endif

#endif /* AUDIOMATRIX_RUST_CORE_H */
