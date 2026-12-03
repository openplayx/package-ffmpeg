import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_ffmpeg/openplayx_ffmpeg.dart';

void main() {
  final ext = Platform.isMacOS ? 'dylib' : 'so';
  final lib =
      Platform.environment['OPX_FFMPEG_LIBRARY'] ??
      File('build/host/libopenplayx_ffmpeg.$ext').absolute.path;
  final skip = File(lib).existsSync() ? null : 'Build host bridge first';
  late MediaProcessor processor;
  late Directory dir;
  setUp(() {
    processor = MediaProcessor(libraryPath: lib);
    dir = Directory.systemTemp.createTempSync('opx_extensions_');
  });
  tearDown(() {
    processor.dispose();
    dir.deleteSync(recursive: true);
  });

  Future<File> run(
    MediaPreset preset,
    String input,
    String name, [
    PlanRequest request = const PlanRequest(),
  ]) async {
    final plan = MediaPlanner.plan(
      preset,
      await processor.probe(input),
      await processor.capabilities(),
      request,
    );
    final output = '${dir.path}/$name.${plan.extension}';
    final result = await processor
        .submit(plan, input: input, output: output)
        .done;
    expect(result.succeeded, isTrue, reason: '${preset.id}: ${result.error}');
    return File(output);
  }

  for (final kind in ['hdr10', 'hlg']) {
    test('$kind produces decodable SDR JPEG, WebP and H.264', () async {
      final input = File('test/fixtures/$kind.mp4').absolute.path;
      expect((await processor.probe(input)).primaryVideo!.isHdr, isTrue);
      expect((await processor.capabilities()).hdrToneMapping, isTrue);
      for (final preset in [
        MediaPreset.imagePreview,
        MediaPreset.imagePreviewWebp,
      ]) {
        final file = await run(
          preset,
          input,
          preset.id,
          const PlanRequest(time: Duration(milliseconds: 500)),
        );
        final codec = await ui.instantiateImageCodec(await file.readAsBytes());
        final frame = await codec.getNextFrame();
        expect(frame.image.width, greaterThan(0));
        final rgba = (await frame.image.toByteData())!;
        expect(rgba.buffer.asUint8List().toSet().length, greaterThan(32));
        frame.image.dispose();
        codec.dispose();
      }
      final sdr = await run(
        MediaPreset.mobile720p,
        input,
        'sdr',
        const PlanRequest(hardware: HardwarePreference.software),
      );
      final stream = (await processor.probe(sdr.path)).primaryVideo!;
      expect(stream.codec, 'h264');
      expect(stream.colorTransfer, 'bt709');
      expect(stream.isHdr, isFalse);
    }, skip: skip);
  }

  test(
    'animated preview contains multiple frames and bounded dimensions/size',
    () async {
      final file = await run(
        MediaPreset.animatedPreview,
        File('test/fixtures/test_video.mp4').absolute.path,
        'preview',
      );
      expect(file.lengthSync(), lessThanOrEqualTo(2 * 1024 * 1024));
      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      expect(codec.frameCount, greaterThan(1));
      var duration = Duration.zero;
      for (var i = 0; i < codec.frameCount; i++) {
        final frame = await codec.getNextFrame();
        expect(frame.image.width, lessThanOrEqualTo(320));
        expect(frame.image.height, lessThanOrEqualTo(180));
        duration += frame.duration;
        frame.image.dispose();
      }
      expect(duration, const Duration(seconds: 6));
      codec.dispose();
    },
    skip: skip,
  );

  test('animated preview applies display rotation to its pixels', () async {
    final output = await run(MediaPreset.animatedPreview,
        File('test/fixtures/rotated-video.mp4').absolute.path, 'rotated');
    final codec = await ui.instantiateImageCodec(await output.readAsBytes());
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 90);
    expect(frame.image.height, 160);
    frame.image.dispose(); codec.dispose();
  }, skip: skip);

  test('fingerprint decodes audio reproducibly without video output', () async {
    const rate = 11025, samples = rate * 24;
    final bytes = ByteData(44 + samples * 2);
    void ascii(int offset, String text) {
      for (var i = 0; i < text.length; i++) {
        bytes.setUint8(offset + i, text.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    ascii(8, 'WAVEfmt ');
    ascii(36, 'data');
    bytes.setUint32(4, bytes.lengthInBytes - 8, Endian.little);
    bytes.setUint32(16, 16, Endian.little);
    bytes.setUint16(20, 1, Endian.little);
    bytes.setUint16(22, 1, Endian.little);
    bytes.setUint32(24, rate, Endian.little);
    bytes.setUint32(28, rate * 2, Endian.little);
    bytes.setUint16(32, 2, Endian.little);
    bytes.setUint16(34, 16, Endian.little);
    bytes.setUint32(40, samples * 2, Endian.little);
    for (var i = 0; i < samples; i++) {
      final frequency = 220 * pow(2, ((i ~/ (rate ~/ 3)) % 19) / 12);
      bytes.setInt16(
        44 + i * 2,
        (sin(2 * pi * frequency * i / rate) * 16000).round(),
        Endian.little,
      );
    }
    final input = File('${dir.path}/music.wav')
      ..writeAsBytesSync(bytes.buffer.asUint8List());
    final first = await run(MediaPreset.audioFingerprint, input.path, 'first');
    final second = await run(
      MediaPreset.audioFingerprint,
      input.path,
      'second',
    );
    expect(first.lengthSync(), greaterThan(100 * 4));
    expect(first.lengthSync() % 4, 0);
    expect(await first.readAsBytes(), await second.readAsBytes());
  }, skip: skip);

  test('DV P7 transport strips EL NALs and DV config without encoding the base layer', () async {
    final input = File('test/fixtures/synthetic-dv7-transport.mp4')
        .absolute
        .path;
    final probe = await processor.probe(input);
    expect(probe.primaryVideo!.dvProfile, 7);
    expect(
      String.fromCharCodes(await File(input).readAsBytes()),
      contains('OPX_SYNTHETIC_EL_LAYER'),
    );
    final plan = MediaPlanner.plan(
      MediaPreset.dvCompatible,
      probe,
      await processor.capabilities(),
      const PlanRequest(),
    );
    expect(plan.values['video_mode'], 'copy');
    expect(plan.warnings, isNotEmpty);
    final output = await run(
      MediaPreset.dvCompatible,
      input,
      'hdr10-compatible',
    );
    final result = await processor.probe(output.path);
    expect(result.primaryVideo!.dvProfile, 0);
    expect(result.primaryVideo!.isHdr, isTrue);
    expect(
      String.fromCharCodes(await output.readAsBytes()),
      isNot(contains('OPX_SYNTHETIC_EL_LAYER')),
    );
    final original = await run(
      MediaPreset.imagePreview,
      File('test/fixtures/hdr10.mp4').absolute.path,
      'original',
      const PlanRequest(time: Duration(milliseconds: 500)),
    );
    final remuxed = await run(
      MediaPreset.imagePreview,
      output.path,
      'remuxed',
      const PlanRequest(time: Duration(milliseconds: 500)),
    );
    expect(await remuxed.readAsBytes(), await original.readAsBytes());
  }, skip: skip);

  test('DV remux refuses profiles other than seven', () async {
    final caps = MediaCapabilities.fromJson({
      'muxers': ['mp4'],
      'bitstream_filters': ['dovi_split'],
    });
    for (final profile in [0, 5, 8]) {
      final probe = MediaProbe.fromJson({
        'streams': [
          {
            'index': 0,
            'type': 'video',
            'codec': 'hevc',
            'decodable': true,
            'dv_profile': profile,
          },
        ],
      });
      expect(
        () => MediaPlanner.plan(
          MediaPreset.dvCompatible,
          probe,
          caps,
          const PlanRequest(),
        ),
        throwsA(isA<MediaException>()),
      );
    }
  });
}
