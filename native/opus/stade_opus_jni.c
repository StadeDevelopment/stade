#include <jni.h>
#include <stdint.h>
#include "stade_opus.h"

static OpusEncoder *encoder_from(jlong handle) {
    return (OpusEncoder *) (intptr_t) handle;
}

static OpusDecoder *decoder_from(jlong handle) {
    return (OpusDecoder *) (intptr_t) handle;
}

JNIEXPORT jlong JNICALL Java_dev_stade_audio_OpusNative_encoderOpen(JNIEnv *env, jclass type, jint bitrate) {
    OpusEncoder *encoder = NULL;
    if (stade_opus_encoder_open((int32_t) bitrate, &encoder) != OPUS_OK) {
        return 0;
    }
    return (jlong) (intptr_t) encoder;
}

JNIEXPORT jint JNICALL Java_dev_stade_audio_OpusNative_encodeFrame(JNIEnv *env, jclass type, jlong handle, jshortArray pcm,
                                                                  jint offset, jbyteArray packet) {
    int16_t frame[STADE_OPUS_FRAME_SAMPLES];
    uint8_t output[STADE_OPUS_MAX_PACKET];
    if (handle == 0 || pcm == NULL || packet == NULL) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    jsize available = (*env)->GetArrayLength(env, pcm);
    jsize capacity = (*env)->GetArrayLength(env, packet);
    if (offset < 0 || available < STADE_OPUS_FRAME_SAMPLES || offset > available - STADE_OPUS_FRAME_SAMPLES || capacity < 1) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    (*env)->GetShortArrayRegion(env, pcm, offset, STADE_OPUS_FRAME_SAMPLES, (jshort *) frame);
    if ((*env)->ExceptionCheck(env)) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    int32_t limit = capacity < STADE_OPUS_MAX_PACKET ? (int32_t) capacity : STADE_OPUS_MAX_PACKET;
    int written = stade_opus_encode_frame(encoder_from(handle), frame, STADE_OPUS_FRAME_SAMPLES, output, limit);
    if (written > 0) {
        (*env)->SetByteArrayRegion(env, packet, 0, written, (const jbyte *) output);
        if ((*env)->ExceptionCheck(env)) {
            return STADE_OPUS_INVALID_ARGUMENT;
        }
    }
    return written;
}

JNIEXPORT void JNICALL Java_dev_stade_audio_OpusNative_encoderClose(JNIEnv *env, jclass type, jlong handle) {
    stade_opus_encoder_close(encoder_from(handle));
}

JNIEXPORT jlong JNICALL Java_dev_stade_audio_OpusNative_decoderOpen(JNIEnv *env, jclass type) {
    OpusDecoder *decoder = NULL;
    if (stade_opus_decoder_open(&decoder) != OPUS_OK) {
        return 0;
    }
    return (jlong) (intptr_t) decoder;
}

JNIEXPORT jint JNICALL Java_dev_stade_audio_OpusNative_decodePacket(JNIEnv *env, jclass type, jlong handle, jbyteArray stream,
                                                                   jint offset, jint length, jshortArray pcm) {
    uint8_t packet[STADE_OPUS_MAX_PACKET];
    int16_t output[STADE_OPUS_FRAME_SAMPLES];
    if (handle == 0 || stream == NULL || pcm == NULL || length < 1 || length > STADE_OPUS_MAX_PACKET || offset < 0) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    jsize available = (*env)->GetArrayLength(env, stream);
    jsize capacity = (*env)->GetArrayLength(env, pcm);
    if (available < length || offset > available - length || capacity < STADE_OPUS_FRAME_SAMPLES) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    (*env)->GetByteArrayRegion(env, stream, offset, length, (jbyte *) packet);
    if ((*env)->ExceptionCheck(env)) {
        return STADE_OPUS_INVALID_ARGUMENT;
    }
    int decoded = stade_opus_decode_packet(decoder_from(handle), packet, length, output, STADE_OPUS_FRAME_SAMPLES);
    if (decoded > 0) {
        (*env)->SetShortArrayRegion(env, pcm, 0, decoded, (const jshort *) output);
        if ((*env)->ExceptionCheck(env)) {
            return STADE_OPUS_INVALID_ARGUMENT;
        }
    }
    return decoded;
}

JNIEXPORT void JNICALL Java_dev_stade_audio_OpusNative_decoderClose(JNIEnv *env, jclass type, jlong handle) {
    stade_opus_decoder_close(decoder_from(handle));
}
