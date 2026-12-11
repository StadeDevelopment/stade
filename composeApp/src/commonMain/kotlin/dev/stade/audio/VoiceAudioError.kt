package dev.stade.audio

import dev.stade.ui.i18n.AppStrings

enum class VoiceAudioError { CodecUnavailable, PlaybackFailed, RecordingFailed }

fun VoiceAudioError.message(strings: AppStrings): String = when (this) {
    VoiceAudioError.CodecUnavailable -> strings.voiceCodecUnavailable
    VoiceAudioError.PlaybackFailed -> strings.voicePlaybackFailed
    VoiceAudioError.RecordingFailed -> strings.voiceRecordingFailed
}
