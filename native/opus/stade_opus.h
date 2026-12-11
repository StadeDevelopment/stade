#ifndef STADE_OPUS_H
#define STADE_OPUS_H

#include <stdint.h>
#include <opus.h>

#define STADE_OPUS_SAMPLE_RATE 16000
#define STADE_OPUS_CHANNELS 1
#define STADE_OPUS_FRAME_SAMPLES 320
#define STADE_OPUS_MAX_FRAME_BYTES 1275
#define STADE_OPUS_MAX_PACKET (1 + STADE_OPUS_MAX_FRAME_BYTES)
#define STADE_OPUS_BITRATE_MIN 6000
#define STADE_OPUS_BITRATE_MAX 64000
#define STADE_OPUS_INVALID_ARGUMENT (-100)
#define STADE_OPUS_UNEXPECTED_DURATION (-101)

int stade_opus_encoder_open(int32_t bitrate, OpusEncoder **encoder);
int stade_opus_encode_frame(OpusEncoder *encoder, const int16_t *pcm, int32_t samples, uint8_t *packet, int32_t capacity);
void stade_opus_encoder_close(OpusEncoder *encoder);
int stade_opus_decoder_open(OpusDecoder **decoder);
int stade_opus_decode_packet(OpusDecoder *decoder, const uint8_t *packet, int32_t length, int16_t *pcm, int32_t capacity);
void stade_opus_decoder_close(OpusDecoder *decoder);

#endif
