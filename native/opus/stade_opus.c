#include <stddef.h>
#include "stade_opus.h"

int stade_opus_encoder_open(int32_t bitrate, OpusEncoder **encoder) {
    int error = OPUS_OK;
    if (encoder == NULL || bitrate < STADE_OPUS_BITRATE_MIN || bitrate > STADE_OPUS_BITRATE_MAX) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    *encoder = NULL;
    OpusEncoder *created = opus_encoder_create(STADE_OPUS_SAMPLE_RATE, STADE_OPUS_CHANNELS, OPUS_APPLICATION_VOIP, &error);
    if (error != OPUS_OK || created == NULL) {
        return error != OPUS_OK ? error : OPUS_ALLOC_FAIL;
    }
    error = opus_encoder_ctl(created, OPUS_SET_BITRATE(bitrate));
    if (error != OPUS_OK) {
        opus_encoder_destroy(created);
        return error;
    }
    *encoder = created;
    return OPUS_OK;
}

int stade_opus_encode_frame(OpusEncoder *encoder, const int16_t *pcm, int32_t samples, uint8_t *packet, int32_t capacity) {
    if (encoder == NULL || pcm == NULL || packet == NULL || samples != STADE_OPUS_FRAME_SAMPLES
        || capacity < 1 || capacity > STADE_OPUS_MAX_PACKET) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    opus_int32 written = opus_encode(encoder, pcm, STADE_OPUS_FRAME_SAMPLES, packet, capacity);
    if (written < 0) {
        return (int) written;
    }
    if (written < 1 || written > capacity) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    return (int) written;
}

void stade_opus_encoder_close(OpusEncoder *encoder) {
    if (encoder != NULL) {
        opus_encoder_destroy(encoder);
    }
}

int stade_opus_decoder_open(OpusDecoder **decoder) {
    int error = OPUS_OK;
    if (decoder == NULL) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    *decoder = NULL;
    OpusDecoder *created = opus_decoder_create(STADE_OPUS_SAMPLE_RATE, STADE_OPUS_CHANNELS, &error);
    if (error != OPUS_OK || created == NULL) {
        return error != OPUS_OK ? error : OPUS_ALLOC_FAIL;
    }
    *decoder = created;
    return OPUS_OK;
}

int stade_opus_decode_packet(OpusDecoder *decoder, const uint8_t *packet, int32_t length, int16_t *pcm, int32_t capacity) {
    if (decoder == NULL || packet == NULL || pcm == NULL || length < 1 || length > STADE_OPUS_MAX_PACKET
        || capacity != STADE_OPUS_FRAME_SAMPLES) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    int samples = opus_packet_get_nb_samples(packet, length, STADE_OPUS_SAMPLE_RATE);
    if (samples < 0) {
        return samples;
    }
    if (samples != STADE_OPUS_FRAME_SAMPLES) {
        return STADE_OPUS_UNEXPECTED_DURATION;
    }
    int decoded = opus_decode(decoder, packet, length, pcm, STADE_OPUS_FRAME_SAMPLES, 0);
    if (decoded < 0) {
        return decoded;
    }
    if (decoded != STADE_OPUS_FRAME_SAMPLES) {
        return STADE_OPUS_UNEXPECTED_DURATION;
    }
    return decoded;
}

void stade_opus_decoder_close(OpusDecoder *decoder) {
    if (decoder != NULL) {
        opus_decoder_destroy(decoder);
    }
}
