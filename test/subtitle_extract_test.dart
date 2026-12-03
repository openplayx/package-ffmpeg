import 'dart:io';

import 'package:archive/archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_ffmpeg/openplayx_ffmpeg.dart';

void main() {
  final ext = Platform.isMacOS ? 'dylib' : 'so';
  final lib =
      Platform.environment['OPX_FFMPEG_LIBRARY'] ??
      File('build/host/libopenplayx_ffmpeg.$ext').absolute.path;
  final skip = File(lib).existsSync() ? null : 'Build the host bridge first';

  for (final container in ['mkv', 'mp4']) {
    test(
      'extracts every UTF-8 cue from $container, preserving timestamps',
      () async {
        final processor = MediaProcessor(libraryPath: lib);
        final dir = Directory.systemTemp.createTempSync('opx_subtitle_');
        try {
          final input = File('test/fixtures/embedded-subtitles.$container')
              .absolute
              .path;
          final probe = await processor.probe(input);
          final subtitle = probe.subtitles.single;
          expect(subtitle.language, 'zho');
          expect(subtitle.isDefault, isTrue);
          expect(subtitle.isForced, isTrue);
          final caps = await processor.capabilities();
          final plan = MediaPlanner.plan(
            MediaPreset.subtitleExtract,
            probe,
            caps,
            PlanRequest(subtitleStream: subtitle.index),
          );
          expect(plan.extension, 'srt');
          final output = '${dir.path}/result.srt';
          final result = await processor
              .submit(plan, input: input, output: output)
              .done;
          expect(result.succeeded, isTrue, reason: '${result.error}');
          final text = await File(output).readAsString();
          expect(text, contains('Hello 世界'));
          expect(text, contains('Second cue'));
          expect(text, contains('Last cue'));
          expect(text, contains('00:00:02,100 --> 00:00:02,800'));
          final extracted = await processor.probe(output);
          expect(extracted.subtitles.single.codec, 'subrip');
        } finally {
          processor.dispose();
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );
  }

  for (final entry in {
    'pgs': 'sup',
    'dvdsub': 'zip',
    'ass-font': 'mks',
    'plain-ass': 'ass',
  }.entries) {
    test(
      'preserves ${entry.key} subtitle data and companion resources',
      () async {
        final processor = MediaProcessor(libraryPath: lib);
        final dir = Directory.systemTemp.createTempSync('opx_bitmap_');
        try {
          final source = entry.key == 'plain-ass'
              ? 'embedded.ass'
              : 'embedded-${entry.key}.mks';
          final input = File('test/fixtures/$source').absolute.path;
          final probe = await processor.probe(input);
          final plan = MediaPlanner.plan(
            MediaPreset.subtitleExtract,
            probe,
            await processor.capabilities(),
            const PlanRequest(),
          );
          expect(plan.extension, entry.value);
          final output = '${dir.path}/out.${plan.extension}';
          final result = await processor
              .submit(plan, input: input, output: output)
              .done;
          expect(result.succeeded, isTrue, reason: '${result.error}');
          if (entry.key == 'dvdsub') {
            final zip = ZipDecoder().decodeBytes(
              await File(output).readAsBytes(),
            );
            expect(
              zip.files.map((f) => f.name),
              containsAll(['subtitles.sub', 'subtitles.idx']),
            );
            final index = String.fromCharCodes(
              zip.findFile('subtitles.idx')!.content,
            );
            expect(index, contains('palette:'));
            expect(index, contains('timestamp:'));
            expect(zip.findFile('subtitles.sub')!.size, greaterThan(2048));
          } else if (entry.key == 'plain-ass') {
            final ass = await File(output).readAsString();
            expect(ass, contains('[V4+ Styles]'));
            expect(ass, contains('Last cue'));
            expect(ass, contains('0:00:02.10,0:00:02.80'));
          } else {
            final extracted = await processor.probe(output);
            expect(
              extracted.subtitles.single.codec,
              probe.subtitles.single.codec,
            );
            if (entry.key == 'ass-font') {
              expect(
                extracted.streams.where((s) => s.type == 'attachment').length,
                1,
              );
            }
          }
        } finally {
          processor.dispose();
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );
  }

  test('rejects an audio/video index selected as a subtitle', () {
    final probe = MediaProbe.fromJson({
      'streams': [
        {'index': 0, 'type': 'video', 'codec': 'h264'},
      ],
    });
    final caps = MediaCapabilities.fromJson({
      'muxers': ['srt'],
    });
    expect(
      () => MediaPlanner.plan(
        MediaPreset.subtitleExtract,
        probe,
        caps,
        const PlanRequest(subtitleStream: 0),
      ),
      throwsA(
        isA<MediaException>().having(
          (e) => e.reason,
          'reason',
          'subtitle_track_not_found',
        ),
      ),
    );
  });
}
