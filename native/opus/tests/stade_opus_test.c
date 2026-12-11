#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "stade_opus.h"

#define FRAMES 150
#define SIGNAL_SAMPLES (FRAMES * STADE_OPUS_FRAME_SAMPLES)

static int failures = 0;
static uint64_t random_state = 0x5eed5eed12345678ULL;

static uint32_t next_random(void) {
    random_state ^= random_state << 13;
    random_state ^= random_state >> 7;
    random_state ^= random_state << 17;
    return (uint32_t) (random_state >> 11);
}

static void expect(int condition, const char *name) {
    if (!condition) {
        failures++;
        printf("FAIL %s\n", name);
    }
}

static void make_signal(const char *kind, int16_t *out) {
    double low = 0.0;
    for (int i = 0; i < SIGNAL_SAMPLES; i++) {
        double t = (double) i / STADE_OPUS_SAMPLE_RATE;
        double value = 0.0;
        if (strcmp(kind, "tone") == 0) {
            value = 0.5 * sin(2.0 * M_PI * 440.0 * t);
        } else if (strcmp(kind, "chirp") == 0) {
            value = 0.5 * sin(2.0 * M_PI * (200.0 * t + 600.0 * t * t));
        } else if (strcmp(kind, "voiced") == 0) {
            double pitch = 140.0;
            for (int h = 1; h <= 12; h++) {
                value += (0.35 / h) * sin(2.0 * M_PI * pitch * h * t);
            }
            value *= 0.6 + 0.4 * sin(2.0 * M_PI * 3.0 * t);
        } else if (strcmp(kind, "noise") == 0) {
            double white = ((double) (next_random() % 65536) / 32768.0) - 1.0;
            low = 0.85 * low + 0.15 * white;
            value = 0.6 * low;
        } else if (strcmp(kind, "square") == 0) {
            value = (fmod(t * 300.0, 1.0) < 0.5) ? 0.999 : -0.999;
        }
        out[i] = (int16_t) lrint(value * 32767.0);
    }
}

static int round_trip(OpusEncoder *encoder, OpusDecoder *decoder, const int16_t *in, int16_t *out, uint8_t *stream, int *stream_length) {
    int position = 0;
    for (int frame = 0; frame < FRAMES; frame++) {
        uint8_t packet[STADE_OPUS_MAX_PACKET];
        int written = stade_opus_encode_frame(encoder, in + frame * STADE_OPUS_FRAME_SAMPLES, STADE_OPUS_FRAME_SAMPLES, packet, STADE_OPUS_MAX_PACKET);
        if (written < 1) {
            return -1;
        }
        stream[position] = (uint8_t) ((written >> 8) & 0xff);
        stream[position + 1] = (uint8_t) (written & 0xff);
        memcpy(stream + position + 2, packet, (size_t) written);
        position += 2 + written;
        if (stade_opus_decode_packet(decoder, packet, written, out + frame * STADE_OPUS_FRAME_SAMPLES, STADE_OPUS_FRAME_SAMPLES) != STADE_OPUS_FRAME_SAMPLES) {
            return -2;
        }
    }
    *stream_length = position;
    return 0;
}

static double aligned_snr(const int16_t *reference, const int16_t *decoded, int *best_delay) {
    double best = -1000.0;
    for (int delay = 0; delay <= 400; delay++) {
        double signal = 0.0;
        double error = 0.0;
        for (int i = 1600; i < SIGNAL_SAMPLES - 400; i++) {
            double r = reference[i];
            double d = decoded[i + delay];
            signal += r * r;
            error += (r - d) * (r - d);
        }
        double snr = 10.0 * log10((signal + 1.0) / (error + 1.0));
        if (snr > best) {
            best = snr;
            *best_delay = delay;
        }
    }
    return best;
}

static double energy_ratio_db(const int16_t *reference, const int16_t *decoded) {
    double a = 1.0;
    double b = 1.0;
    for (int i = 1600; i < SIGNAL_SAMPLES; i++) {
        a += (double) reference[i] * reference[i];
        b += (double) decoded[i] * decoded[i];
    }
    return 10.0 * log10(b / a);
}

static void test_arguments(void) {
    OpusEncoder *encoder = NULL;
    OpusDecoder *decoder = NULL;
    int16_t pcm[STADE_OPUS_FRAME_SAMPLES] = {0};
    uint8_t packet[STADE_OPUS_MAX_PACKET + 2] = {0};
    expect(stade_opus_encoder_open(5999, &encoder) == STADE_OPUS_INVALID_ARGUMENT, "bitrate_below_minimum");
    expect(stade_opus_encoder_open(64001, &encoder) == STADE_OPUS_INVALID_ARGUMENT, "bitrate_above_maximum");
    expect(stade_opus_encoder_open(20000, NULL) == STADE_OPUS_INVALID_ARGUMENT, "encoder_null_out");
    expect(stade_opus_encoder_open(20000, &encoder) == OPUS_OK && encoder != NULL, "encoder_open");
    expect(stade_opus_decoder_open(&decoder) == OPUS_OK && decoder != NULL, "decoder_open");
    expect(stade_opus_encode_frame(NULL, pcm, 320, packet, 1275) == STADE_OPUS_INVALID_ARGUMENT, "encode_null_encoder");
    expect(stade_opus_encode_frame(encoder, NULL, 320, packet, 1275) == STADE_OPUS_INVALID_ARGUMENT, "encode_null_pcm");
    expect(stade_opus_encode_frame(encoder, pcm, 319, packet, 1275) == STADE_OPUS_INVALID_ARGUMENT, "encode_short_frame");
    expect(stade_opus_encode_frame(encoder, pcm, 640, packet, 1275) == STADE_OPUS_INVALID_ARGUMENT, "encode_long_frame");
    expect(stade_opus_encode_frame(encoder, pcm, 320, packet, 0) == STADE_OPUS_INVALID_ARGUMENT, "encode_zero_capacity");
    expect(stade_opus_encode_frame(encoder, pcm, 320, packet, 1277) == STADE_OPUS_INVALID_ARGUMENT, "encode_capacity_too_large");
    expect(stade_opus_encode_frame(encoder, pcm, 320, packet, 1276) > 0, "encode_capacity_full_packet");
    expect(stade_opus_decode_packet(decoder, packet, 0, pcm, 320) == STADE_OPUS_INVALID_ARGUMENT, "decode_zero_length");
    expect(stade_opus_decode_packet(decoder, packet, 1277, pcm, 320) == STADE_OPUS_INVALID_ARGUMENT, "decode_length_too_large");
    expect(stade_opus_decode_packet(decoder, packet, 10, pcm, 319) == STADE_OPUS_INVALID_ARGUMENT, "decode_small_capacity");
    expect(stade_opus_decode_packet(NULL, packet, 10, pcm, 320) == STADE_OPUS_INVALID_ARGUMENT, "decode_null_decoder");
    expect(stade_opus_decode_packet(decoder, NULL, 10, pcm, 320) == STADE_OPUS_INVALID_ARGUMENT, "decode_null_packet");
    uint8_t forty_ms[3] = {(uint8_t) ((10 << 3) | 0), 0, 0};
    expect(stade_opus_decode_packet(decoder, forty_ms, 3, pcm, 320) == STADE_OPUS_UNEXPECTED_DURATION, "decode_rejects_40ms_packet");
    uint8_t two_frames[3] = {(uint8_t) ((9 << 3) | 1), 0, 0};
    expect(stade_opus_decode_packet(decoder, two_frames, 3, pcm, 320) < 0, "decode_rejects_two_frame_packet");
    stade_opus_encoder_close(encoder);
    stade_opus_decoder_close(decoder);
    stade_opus_encoder_close(NULL);
    stade_opus_decoder_close(NULL);
}

static void test_packet_size_limits(FILE *report) {
    int error = OPUS_OK;
    OpusEncoder *wide = opus_encoder_create(STADE_OPUS_SAMPLE_RATE, STADE_OPUS_CHANNELS, OPUS_APPLICATION_VOIP, &error);
    OpusDecoder *decoder = NULL;
    stade_opus_decoder_open(&decoder);
    int16_t pcm[STADE_OPUS_FRAME_SAMPLES];
    int16_t out[STADE_OPUS_FRAME_SAMPLES];
    uint8_t packet[STADE_OPUS_MAX_PACKET + 8];
    for (int i = 0; i < STADE_OPUS_FRAME_SAMPLES; i++) {
        pcm[i] = (int16_t) (next_random() & 0xffff);
    }
    opus_encoder_ctl(wide, OPUS_SET_VBR(0));
    opus_encoder_ctl(wide, OPUS_SET_BITRATE(OPUS_BITRATE_MAX));
    int largest = opus_encode(wide, pcm, STADE_OPUS_FRAME_SAMPLES, packet, STADE_OPUS_MAX_PACKET);
    int frames = largest > 0 ? opus_packet_get_nb_frames(packet, largest) : -1;
    int decoded = largest > 0 ? stade_opus_decode_packet(decoder, packet, largest, out, STADE_OPUS_FRAME_SAMPLES) : -1;
    fprintf(report, "limit capped_packet=%d frames=%d toc_code=%d decoded=%d\n", largest, frames, largest > 0 ? packet[0] & 3 : -1, decoded);
    expect(largest == STADE_OPUS_MAX_PACKET, "libopus_emits_1276_byte_packet_when_capped");
    expect(frames == 1, "max_packet_has_one_frame");
    expect(decoded == STADE_OPUS_FRAME_SAMPLES, "max_valid_packet_decodes");
    int padded = opus_encode(wide, pcm, STADE_OPUS_FRAME_SAMPLES, packet, STADE_OPUS_MAX_PACKET + 8);
    int padded_result = padded > 0 ? stade_opus_decode_packet(decoder, packet, padded, out, STADE_OPUS_FRAME_SAMPLES) : 0;
    fprintf(report, "limit uncapped_cbr_padded_packet=%d toc_code=%d wrapper_result=%d\n", padded, padded > 0 ? packet[0] & 3 : -1, padded_result);
    expect(padded > STADE_OPUS_MAX_PACKET && padded_result == STADE_OPUS_INVALID_ARGUMENT, "padded_packet_above_bound_rejected");
    uint8_t code0[STADE_OPUS_MAX_PACKET + 1];
    for (int i = 0; i < (int) sizeof(code0); i++) {
        code0[i] = (uint8_t) next_random();
    }
    code0[0] = (uint8_t) (9 << 3);
    expect(stade_opus_decode_packet(decoder, code0, STADE_OPUS_MAX_PACKET + 1, out, STADE_OPUS_FRAME_SAMPLES) == STADE_OPUS_INVALID_ARGUMENT, "reject_1277_byte_packet");
    expect(opus_packet_get_nb_frames(code0, STADE_OPUS_MAX_PACKET + 1) == 1, "toc_reports_one_frame");
    expect(opus_decode(decoder, code0, STADE_OPUS_MAX_PACKET + 1, out, STADE_OPUS_FRAME_SAMPLES, 0) == OPUS_INVALID_PACKET, "libopus_rejects_1276_byte_frame");
    opus_encoder_destroy(wide);
    stade_opus_decoder_close(decoder);
}

static void test_quality(FILE *report, const char *label) {
    const char *kinds[] = {"tone", "chirp", "voiced", "noise", "square", "silence"};
    int16_t *in = calloc(SIGNAL_SAMPLES, sizeof(int16_t));
    int16_t *out = calloc(SIGNAL_SAMPLES + 400, sizeof(int16_t));
    uint8_t *stream = calloc(FRAMES * (2 + STADE_OPUS_MAX_PACKET), 1);
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        OpusEncoder *encoder = NULL;
        OpusDecoder *decoder = NULL;
        memset(in, 0, SIGNAL_SAMPLES * sizeof(int16_t));
        memset(out, 0, (SIGNAL_SAMPLES + 400) * sizeof(int16_t));
        make_signal(kinds[k], in);
        stade_opus_encoder_open(20000, &encoder);
        stade_opus_decoder_open(&decoder);
        int length = 0;
        int status = round_trip(encoder, decoder, in, out, stream, &length);
        int delay = 0;
        double snr = aligned_snr(in, out, &delay);
        double ratio = energy_ratio_db(in, out);
        double bitrate = (double) (length - 2 * FRAMES) * 8.0 / ((double) FRAMES * 0.02);
        fprintf(report, "%s %s status=%d snr_db=%.2f delay=%d energy_ratio_db=%.2f payload_bps=%.0f stream_bytes=%d\n",
                label, kinds[k], status, snr, delay, ratio, bitrate, length);
        expect(status == 0, kinds[k]);
        if (strcmp(kinds[k], "silence") != 0) {
            expect(ratio > -6.0 && ratio < 3.0, "energy_preserved");
            expect(bitrate < 26000.0, "bitrate_near_20k");
        }
        if (strcmp(kinds[k], "tone") == 0) {
            expect(snr > 8.0, "waveform_snr");
        }
        char path[256];
        snprintf(path, sizeof(path), "%s-%s.stream", label, kinds[k]);
        FILE *file = fopen(path, "wb");
        if (file != NULL) {
            fwrite(stream, 1, (size_t) length, file);
            fclose(file);
        }
        stade_opus_encoder_close(encoder);
        stade_opus_decoder_close(decoder);
    }
    free(in);
    free(out);
    free(stream);
}

static void test_cross_decode(FILE *report, const char *encoded_label, const char *label) {
    const char *kinds[] = {"tone", "chirp", "voiced", "noise", "square", "silence"};
    for (size_t k = 0; k < sizeof(kinds) / sizeof(kinds[0]); k++) {
        char path[256];
        snprintf(path, sizeof(path), "%s-%s.stream", encoded_label, kinds[k]);
        FILE *file = fopen(path, "rb");
        if (file == NULL) {
            failures++;
            printf("FAIL missing %s\n", path);
            continue;
        }
        uint8_t *stream = malloc(FRAMES * (2 + STADE_OPUS_MAX_PACKET));
        size_t length = fread(stream, 1, FRAMES * (2 + STADE_OPUS_MAX_PACKET), file);
        fclose(file);
        int16_t *in = calloc(SIGNAL_SAMPLES, sizeof(int16_t));
        int16_t *out = calloc(SIGNAL_SAMPLES + 400, sizeof(int16_t));
        random_state = 0x5eed5eed12345678ULL;
        make_signal(kinds[k], in);
        OpusDecoder *decoder = NULL;
        stade_opus_decoder_open(&decoder);
        size_t position = 0;
        int frames = 0;
        int ok = 1;
        while (position + 2 <= length) {
            int packet_length = (stream[position] << 8) | stream[position + 1];
            if (position + 2 + (size_t) packet_length > length || frames >= FRAMES) {
                ok = 0;
                break;
            }
            if (stade_opus_decode_packet(decoder, stream + position + 2, packet_length, out + frames * STADE_OPUS_FRAME_SAMPLES, STADE_OPUS_FRAME_SAMPLES) != STADE_OPUS_FRAME_SAMPLES) {
                ok = 0;
                break;
            }
            position += 2 + (size_t) packet_length;
            frames++;
        }
        int delay = 0;
        double snr = aligned_snr(in, out, &delay);
        double ratio = energy_ratio_db(in, out);
        fprintf(report, "cross %s->%s %s frames=%d ok=%d snr_db=%.2f energy_ratio_db=%.2f\n", encoded_label, label, kinds[k], frames, ok, snr, ratio);
        expect(ok && frames == FRAMES && position == length, "cross_decode_framing");
        stade_opus_decoder_close(decoder);
        free(stream);
        free(in);
        free(out);
    }
}

static void test_fuzz(FILE *report, int iterations) {
    OpusDecoder *decoder = NULL;
    OpusEncoder *encoder = NULL;
    stade_opus_decoder_open(&decoder);
    stade_opus_encoder_open(20000, &encoder);
    int16_t pcm[STADE_OPUS_FRAME_SAMPLES];
    int16_t source[STADE_OPUS_FRAME_SAMPLES];
    uint8_t valid[STADE_OPUS_MAX_PACKET];
    uint8_t packet[STADE_OPUS_MAX_PACKET];
    for (int i = 0; i < STADE_OPUS_FRAME_SAMPLES; i++) {
        source[i] = (int16_t) (10000.0 * sin(i * 0.2));
    }
    int valid_length = stade_opus_encode_frame(encoder, source, STADE_OPUS_FRAME_SAMPLES, valid, STADE_OPUS_MAX_PACKET);
    int accepted = 0;
    int rejected = 0;
    int bad = 0;
    for (int n = 0; n < iterations; n++) {
        int length;
        int mode = n % 3;
        if (mode == 0) {
            length = 1 + (int) (next_random() % STADE_OPUS_MAX_PACKET);
            for (int i = 0; i < length; i++) {
                packet[i] = (uint8_t) next_random();
            }
        } else if (mode == 1) {
            length = valid_length;
            memcpy(packet, valid, (size_t) length);
            int flips = 1 + (int) (next_random() % 8);
            for (int f = 0; f < flips; f++) {
                packet[next_random() % (uint32_t) length] ^= (uint8_t) (1u << (next_random() % 8));
            }
        } else {
            length = 1 + (int) (next_random() % (uint32_t) valid_length);
            memcpy(packet, valid, (size_t) length);
        }
        int result = stade_opus_decode_packet(decoder, packet, length, pcm, STADE_OPUS_FRAME_SAMPLES);
        if (result == STADE_OPUS_FRAME_SAMPLES) {
            accepted++;
        } else if (result < 0) {
            rejected++;
        } else {
            bad++;
        }
    }
    fprintf(report, "fuzz iterations=%d accepted=%d rejected=%d unexpected=%d\n", iterations, accepted, rejected, bad);
    expect(bad == 0, "fuzz_no_partial_results");
    stade_opus_decoder_close(decoder);
    stade_opus_encoder_close(encoder);
}

int main(int argc, char **argv) {
    const char *label = argc > 1 ? argv[1] : "host";
    const char *other = argc > 2 && argv[2][0] != '\0' ? argv[2] : NULL;
    int iterations = argc > 3 ? atoi(argv[3]) : 200000;
    FILE *report = stdout;
    printf("%s\n", opus_get_version_string());
    test_arguments();
    test_packet_size_limits(report);
    test_quality(report, label);
    if (other != NULL) {
        test_cross_decode(report, other, label);
    }
    test_fuzz(report, iterations);
    printf("RESULT %s failures=%d\n", failures == 0 ? "PASS" : "FAIL", failures);
    return failures == 0 ? 0 : 1;
}
