import 'models.dart';

enum MediaOperation { transcode, extractAudio, snapshot, extractSubtitle }

/// Host-defined, controlled execution plans. Callers choose a preset and a
/// few explicit parameters; FFmpeg options are never passed through.
class MediaPreset {
  const MediaPreset._(this.id, this.revision, this.operation, this.summary);
  final String id;
  final int revision;
  final MediaOperation operation;
  final String summary;

  static const mobile720p = MediaPreset._(
    'video.mobile.720p',
    1,
    MediaOperation.transcode,
    'Scale down to fit 1280x720 (never upscale) and encode H.264 (or MPEG-4 Part 2 without an H.264 encoder) + AAC into MP4.',
  );
  static const remuxMp4 = MediaPreset._(
    'video.remux.mp4',
    1,
    MediaOperation.transcode,
    'Copy compatible video/audio (and mov_text subtitle) tracks into MP4 without re-encoding.',
  );
  static const audioOriginal = MediaPreset._(
    'audio.extract.original',
    1,
    MediaOperation.extractAudio,
    'Copy the selected audio track into a matching audio container.',
  );
  static const speechWav = MediaPreset._(
    'audio.speech.wav',
    1,
    MediaOperation.extractAudio,
    'Decode and resample the selected audio to 16 kHz mono 16-bit PCM WAV.',
  );
  static const imagePreview = MediaPreset._(
    'image.preview',
    1,
    MediaOperation.snapshot,
    'Decode one frame at the given time, fit within 1280x720, honour rotation, save as JPEG.',
  );
  static const subtitleExtract = MediaPreset._(
    'subtitle.extract',
    1,
    MediaOperation.extractSubtitle,
    'Extract subtitles without OCR. Preserve SRT, ASS, WebVTT and PGS; convert mov_text to UTF-8 SRT. DVD exports a ZIP containing the lossless .sub/.idx pair; ASS fonts and DVB use Matroska subtitle bundles.',
  );
  static const imagePreviewWebp = MediaPreset._(
    'image.preview.webp',
    1,
    MediaOperation.snapshot,
    'Decode one frame, tone-map HDR to SDR, fit within 1280x720 and save WebP.',
  );
  static const audioFingerprint = MediaPreset._(
    'audio.fingerprint',
    1,
    MediaOperation.extractAudio,
    'Generate raw Chromaprint fingerprints from up to ten minutes of audio.',
  );
  static const animatedPreview = MediaPreset._(
    'image.animated-preview',
    1,
    MediaOperation.snapshot,
    'Three short excerpts as a six-second WebP preview, 2 fps, at most 320x180 and 2 MiB.',
  );
  static const dvCompatible = MediaPreset._(
    'video.remux.dv-compatible',
    1,
    MediaOperation.transcode,
    'Copy the HDR10 base layer of Dolby Vision Profile 7 to MP4. Drops enhancement-layer and Dolby Vision metadata; FEL detail is lost.',
  );

  static const all = [
    mobile720p,
    remuxMp4,
    audioOriginal,
    speechWav,
    imagePreview,
    subtitleExtract,
    imagePreviewWebp,
    audioFingerprint,
    animatedPreview,
    dvCompatible,
  ];

  static MediaPreset? byId(String id) =>
      all.where((p) => p.id == id).firstOrNull;
}

/// A validated plan; input/output are bound later by the processor.
class MediaPlan {
  const MediaPlan(
    this.preset,
    this.extension,
    this.values, {
    this.expects,
    this.warnings = const [],
  });
  final List<String> warnings;
  final MediaPreset preset;

  /// Output file extension without dot (e.g. `mp4`, `jpg`).
  final String extension;
  final Map<String, Object> values;

  /// Stream types the validated output must contain.
  final Set<String>? expects;

  Map<String, Object> bind(String input, String output) => {
    ...values,
    'input': input,
    'output': output,
  };
}

class PlanRequest {
  const PlanRequest({
    this.start,
    this.end,
    this.time,
    this.audioStream,
    this.subtitleStream,
    this.hardware = HardwarePreference.auto,
  });
  final Duration? start;
  final Duration? end;
  final Duration? time;
  final int? audioStream;
  final int? subtitleStream;
  final HardwarePreference hardware;
}

enum HardwarePreference { auto, hardware, software }

class PresetAvailability {
  const PresetAvailability(this.preset, this.available, [this.reason]);
  final MediaPreset preset;
  final bool available;
  final String? reason;
}

/// Pure planning: compatibility checks from the probe and the device's
/// measured capabilities. Throws [MediaException] with a short reason
/// instead of silently re-encoding or dropping tracks.
abstract final class MediaPlanner {
  static const _mp4Video = {'h264', 'hevc', 'mpeg4', 'av1', 'vp9'};
  static const _mp4Audio = {
    'aac',
    'mp3',
    'ac3',
    'eac3',
    'flac',
    'opus',
    'alac',
  };
  static const _mp4Subtitle = {'mov_text'};

  /// Presets usable with this build/device (and with [probe] when given).
  static List<PresetAvailability> availability(
    MediaCapabilities caps, {
    MediaProbe? probe,
  }) => [
    for (final preset in MediaPreset.all)
      () {
        final missing = _missingCapability(preset, caps);
        if (missing != null) return PresetAvailability(preset, false, missing);
        if (probe == null) return PresetAvailability(preset, true);
        try {
          plan(
            preset,
            probe,
            caps,
            preset.operation == MediaOperation.snapshot
                ? PlanRequest(
                    time: Duration(microseconds: probe.durationUs ~/ 2),
                  )
                : const PlanRequest(),
          );
          return PresetAvailability(preset, true);
        } on MediaException catch (e) {
          return PresetAvailability(preset, false, e.reason ?? e.code.name);
        }
      }(),
  ];

  static String? _missingCapability(MediaPreset p, MediaCapabilities c) {
    if (!c.available) return 'module_unavailable';
    switch (p.id) {
      case 'video.mobile.720p':
        if (!c.muxers.contains('mp4')) return 'muxer_unavailable';
        if (!c.encoders.contains('aac')) return 'encoder_unavailable:aac';
        if (_videoEncoder(c, HardwarePreference.auto) == null) {
          return 'encoder_unavailable:video';
        }
      case 'video.remux.mp4':
        if (!c.muxers.contains('mp4')) return 'muxer_unavailable';
      case 'audio.extract.original':
        if (!c.muxers.contains('matroska')) return 'muxer_unavailable';
      case 'audio.speech.wav':
        if (!c.muxers.contains('wav')) return 'muxer_unavailable';
        if (!c.encoders.contains('pcm_s16le')) {
          return 'encoder_unavailable:pcm_s16le';
        }
      case 'image.preview':
        if (!c.encoders.contains('mjpeg')) return 'encoder_unavailable:mjpeg';
      case 'subtitle.extract':
        if (!c.muxers.contains('srt')) return 'muxer_unavailable:srt';
      case 'image.preview.webp':
        if (!c.encoders.contains('libwebp')) {
          return 'encoder_unavailable:libwebp';
        }
      case 'audio.fingerprint':
        if (!c.muxers.contains('chromaprint')) {
          return 'muxer_unavailable:chromaprint';
        }
        if (!c.encoders.contains('pcm_s16le')) {
          return 'encoder_unavailable:pcm_s16le';
        }
      case 'image.animated-preview':
        if (!c.encoders.contains('libwebp_anim')) {
          return 'encoder_unavailable:libwebp_anim';
        }
      case 'video.remux.dv-compatible':
        if (!c.muxers.contains('mp4')) return 'muxer_unavailable:mp4';
        if (!c.bitstreamFilters.contains('dovi_split')) {
          return 'bitstream_filter_unavailable:dovi_split';
        }
    }
    return null;
  }

  static String? _videoEncoder(MediaCapabilities c, HardwarePreference pref) {
    final hw = c.hardwareVideoEncoder;
    final software = [
      'libx264',
      'mpeg4',
    ].where(c.encoders.contains).firstOrNull;
    return switch (pref) {
      HardwarePreference.hardware => hw,
      HardwarePreference.software => software,
      HardwarePreference.auto => hw ?? software,
    };
  }

  static MediaPlan plan(
    MediaPreset preset,
    MediaProbe probe,
    MediaCapabilities caps,
    PlanRequest request,
  ) {
    final missing = _missingCapability(preset, caps);
    if (missing != null) {
      throw MediaException(
        missing == 'module_unavailable'
            ? MediaErrorCode.unavailable
            : missing.startsWith('encoder')
            ? MediaErrorCode.encoderUnavailable
            : MediaErrorCode.presetIncompatible,
        missing,
      );
    }
    final range = _range(probe, request);
    return switch (preset.id) {
      'video.mobile.720p' => _mobile(preset, probe, caps, request, range),
      'video.remux.mp4' => _remux(preset, probe, request, range),
      'audio.extract.original' => _audioCopy(preset, probe, request, range),
      'audio.speech.wav' => _speech(preset, probe, request, range),
      'image.preview' ||
      'image.preview.webp' => _snapshot(preset, probe, caps, request),
      'audio.fingerprint' => _fingerprint(preset, probe, request, range),
      'image.animated-preview' => _animated(preset, probe, caps),
      'video.remux.dv-compatible' => _dvRemux(preset, probe, request, range),
      'subtitle.extract' => _subtitle(preset, probe, caps, request, range),
      _ => throw const MediaException(MediaErrorCode.invalidArgument),
    };
  }

  static Map<String, Object> _range(MediaProbe probe, PlanRequest r) {
    final start = r.start?.inMicroseconds ?? 0;
    final end = r.end?.inMicroseconds ?? 0;
    final duration = probe.durationUs;
    if (start < 0 || end < 0 || (end > 0 && end <= start)) {
      throw const MediaException(
        MediaErrorCode.invalidArgument,
        'invalid_range',
      );
    }
    if (duration > 0 && (start >= duration || end > duration + 1000000)) {
      throw const MediaException(
        MediaErrorCode.invalidArgument,
        'range_outside_media',
      );
    }
    return {'start_us': start, if (end > 0) 'end_us': end};
  }

  static MediaStreamInfo? _audio(MediaProbe probe, PlanRequest r) {
    if (r.audioStream == null) return probe.primaryAudio;
    final s = probe.stream(r.audioStream!);
    if (s == null || !s.isAudio) {
      throw const MediaException(
        MediaErrorCode.invalidArgument,
        'audio_track_not_found',
      );
    }
    return s;
  }

  static MediaPlan _mobile(
    MediaPreset preset,
    MediaProbe probe,
    MediaCapabilities caps,
    PlanRequest r,
    Map<String, Object> range,
  ) {
    final video = probe.primaryVideo;
    if (video == null) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'no_decodable_video',
      );
    }
    if (video.dvProfile == 5 || (video.isHdr && !caps.hdrToneMapping)) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'hdr_not_supported',
      );
    }
    if (r.subtitleStream != null) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'subtitle_burn_in_not_supported',
      );
    }
    final encoder = _videoEncoder(caps, r.hardware);
    if (encoder == null) {
      throw MediaException(
        MediaErrorCode.encoderUnavailable,
        r.hardware == HardwarePreference.hardware
            ? 'hardware_encoder_unavailable'
            : 'encoder_unavailable:video',
      );
    }
    final audio = _audio(probe, r);
    if (audio != null && !audio.decodable) {
      throw const MediaException(
        MediaErrorCode.inputUnsupported,
        'audio_not_decodable',
      );
    }
    return MediaPlan(
      preset,
      'mp4',
      {
        'operation': 'transcode',
        'format': 'mp4',
        'video_stream': video.index,
        'video_mode': 'encode',
        'video_codec': encoder,
        'video_bitrate': encoder == 'mpeg4' ? 3500000 : 2500000,
        'max_long': 1280,
        'max_short': 720,
        if (audio != null) ...{
          'audio_stream': audio.index,
          'audio_mode': 'encode',
          'audio_codec': 'aac',
          'audio_bitrate': 128000,
          'channels': 2,
        },
        ...range,
      },
      expects: {'video', if (audio != null) 'audio'},
    );
  }

  static MediaPlan _remux(
    MediaPreset preset,
    MediaProbe probe,
    PlanRequest r,
    Map<String, Object> range,
  ) {
    final video = probe.primaryVideo ?? probe.video.firstOrNull;
    final audio = _audio(probe, r);
    MediaStreamInfo? subtitle;
    if (r.subtitleStream != null) {
      subtitle = probe.stream(r.subtitleStream!);
      if (subtitle == null || !subtitle.isSubtitle) {
        throw const MediaException(
          MediaErrorCode.invalidArgument,
          'subtitle_track_not_found',
        );
      }
      if (!_mp4Subtitle.contains(subtitle.codec)) {
        throw MediaException(
          MediaErrorCode.presetIncompatible,
          'subtitle_not_mp4_compatible:${subtitle.codec}',
        );
      }
    }
    if (video == null && audio == null) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'no_tracks',
      );
    }
    if (video != null && !_mp4Video.contains(video.codec)) {
      throw MediaException(
        MediaErrorCode.presetIncompatible,
        'video_not_mp4_compatible:${video.codec}',
      );
    }
    if (audio != null && !_mp4Audio.contains(audio.codec)) {
      throw MediaException(
        MediaErrorCode.presetIncompatible,
        'audio_not_mp4_compatible:${audio.codec}',
      );
    }
    return MediaPlan(
      preset,
      'mp4',
      {
        'operation': 'remux',
        'format': 'mp4',
        if (video != null) ...{
          'video_stream': video.index,
          'video_mode': 'copy',
        },
        if (audio != null) ...{
          'audio_stream': audio.index,
          'audio_mode': 'copy',
        },
        if (subtitle != null) ...{
          'subtitle_stream': subtitle.index,
          'subtitle_mode': 'copy',
        },
        ...range,
      },
      expects: {if (video != null) 'video', if (audio != null) 'audio'},
    );
  }

  static MediaStreamInfo _requireAudio(MediaProbe probe, PlanRequest r) {
    final audio = _audio(probe, r);
    if (audio == null) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'no_audio_track',
      );
    }
    return audio;
  }

  static MediaPlan _audioCopy(
    MediaPreset preset,
    MediaProbe probe,
    PlanRequest r,
    Map<String, Object> range,
  ) {
    final audio = _requireAudio(probe, r);
    final (format, ext) = switch (audio.codec) {
      'aac' || 'alac' => ('ipod', 'm4a'),
      'mp3' => ('mp3', 'mp3'),
      'flac' => ('flac', 'flac'),
      _ => ('matroska', 'mka'),
    };
    return MediaPlan(
      preset,
      ext,
      {
        'operation': 'remux',
        'format': format,
        'audio_stream': audio.index,
        'audio_mode': 'copy',
        ...range,
      },
      expects: {'audio'},
    );
  }

  static MediaPlan _speech(
    MediaPreset preset,
    MediaProbe probe,
    PlanRequest r,
    Map<String, Object> range,
  ) {
    final audio = _requireAudio(probe, r);
    if (!audio.decodable) {
      throw const MediaException(
        MediaErrorCode.inputUnsupported,
        'audio_not_decodable',
      );
    }
    return MediaPlan(
      preset,
      'wav',
      {
        'operation': 'transcode',
        'format': 'wav',
        'audio_stream': audio.index,
        'audio_mode': 'encode',
        'audio_codec': 'pcm_s16le',
        'sample_rate': 16000,
        'channels': 1,
        ...range,
      },
      expects: {'audio'},
    );
  }

  static MediaPlan _subtitle(
    MediaPreset preset,
    MediaProbe probe,
    MediaCapabilities caps,
    PlanRequest request,
    Map<String, Object> range,
  ) {
    final subtitle = request.subtitleStream == null
        ? probe.subtitles.where((s) => s.isDefault).firstOrNull ??
              probe.subtitles.firstOrNull
        : probe.stream(request.subtitleStream!);
    if (subtitle == null || !subtitle.isSubtitle) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'subtitle_track_not_found',
      );
    }
    final preserveFonts =
        (subtitle.codec == 'ass' || subtitle.codec == 'ssa') &&
        probe.streams.any((s) => s.type == 'attachment');
    final (format, extension) = switch (subtitle.codec) {
      'subrip' => ('srt', 'srt'),
      'ass' || 'ssa' => preserveFonts ? ('matroska', 'mks') : ('ass', 'ass'),
      'webvtt' => ('webvtt', 'vtt'),
      'mov_text' => ('srt', 'srt'),
      'hdmv_pgs_subtitle' => ('sup', 'sup'),
      'dvd_subtitle' => ('vob', 'zip'),
      'dvb_subtitle' => ('matroska', 'mks'),
      _ => throw MediaException(
        MediaErrorCode.presetIncompatible,
        'subtitle_codec_not_supported:${subtitle.codec}',
      ),
    };
    final encode = subtitle.codec == 'mov_text';
    if (!caps.muxers.contains(format)) {
      throw MediaException(
        MediaErrorCode.presetIncompatible,
        'muxer_unavailable:$format',
      );
    }
    if (encode && !caps.encoders.contains('subrip')) {
      throw const MediaException(
        MediaErrorCode.encoderUnavailable,
        'encoder_unavailable:subrip',
      );
    }
    return MediaPlan(preset, extension, {
      'operation': encode ? 'transcode' : 'remux',
      'format': format,
      'subtitle_stream': subtitle.index,
      'subtitle_mode': encode ? 'encode' : 'copy',
      if (encode) 'subtitle_codec': 'subrip',
      if (preserveFonts) 'subtitle_attachments': 1,
      if (subtitle.codec == 'dvd_subtitle') 'subtitle_vobsub': 1,
      ...range,
    }, expects: subtitle.codec == 'dvd_subtitle' ? null : {'subtitle'});
  }

  static MediaPlan _dvRemux(
    MediaPreset preset,
    MediaProbe probe,
    PlanRequest request,
    Map<String, Object> range,
  ) {
    final video = probe.primaryVideo ?? probe.video.firstOrNull;
    if (video?.codec != 'hevc' || video?.dvProfile != 7) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'dv_profile_7_required',
      );
    }
    final plan = _remux(preset, probe, request, range);
    return MediaPlan(
      preset,
      'mp4',
      {...plan.values, 'dv_compatible': 1},
      expects: plan.expects,
      warnings: const ['dv_enhancement_layer_discarded_hdr10_output'],
    );
  }

  static MediaPlan _animated(
    MediaPreset preset,
    MediaProbe probe,
    MediaCapabilities caps,
  ) {
    final video = probe.primaryVideo;
    if (video == null || probe.durationUs <= 0) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'video_with_duration_required',
      );
    }
    if (video.dvProfile == 5 || (video.isHdr && !caps.hdrToneMapping)) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'hdr_not_supported',
      );
    }
    return MediaPlan(preset, 'webp', {
      'operation': 'animated_preview',
      'video_stream': video.index,
      'timeout_ms': 120000,
    });
  }

  static MediaPlan _fingerprint(
    MediaPreset preset,
    MediaProbe probe,
    PlanRequest request,
    Map<String, Object> range,
  ) {
    final audio = _requireAudio(probe, request);
    if (!audio.decodable) {
      throw const MediaException(
        MediaErrorCode.inputUnsupported,
        'audio_not_decodable',
      );
    }
    final start = range['start_us'] as int;
    final requestedEnd = range['end_us'] as int? ?? probe.durationUs;
    final limit = start + 600000000;
    final end = requestedEnd > start && requestedEnd < limit
        ? requestedEnd
        : limit;
    return MediaPlan(preset, 'chroma', {
      'operation': 'transcode',
      'format': 'chromaprint',
      'audio_stream': audio.index,
      'audio_mode': 'encode',
      'audio_codec': 'pcm_s16le',
      'sample_rate': 11025,
      'channels': 1,
      'start_us': start,
      'end_us': end,
    });
  }

  static MediaPlan _snapshot(
    MediaPreset preset,
    MediaProbe probe,
    MediaCapabilities caps,
    PlanRequest r,
  ) {
    final video = probe.primaryVideo;
    if (video == null) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'no_decodable_video',
      );
    }
    if (video.dvProfile == 5 || (video.isHdr && !caps.hdrToneMapping)) {
      throw const MediaException(
        MediaErrorCode.presetIncompatible,
        'hdr_not_supported',
      );
    }
    final time = r.time?.inMicroseconds;
    if (time == null || time < 0) {
      throw const MediaException(MediaErrorCode.invalidArgument, 'time');
    }
    if (probe.durationUs > 0 && time >= probe.durationUs) {
      throw const MediaException(
        MediaErrorCode.invalidArgument,
        'time_outside_media',
      );
    }
    final webp = preset.id == 'image.preview.webp';
    return MediaPlan(preset, webp ? 'webp' : 'jpg', {
      'operation': 'snapshot',
      'video_stream': video.index,
      'time_us': time,
      'image_codec': webp ? 'libwebp' : 'mjpeg',
      'image_quality': 3,
      'max_long': 1280,
      'max_short': 720,
      'timeout_ms': 60000,
    });
  }
}
