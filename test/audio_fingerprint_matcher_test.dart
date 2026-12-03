import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:openplayx_ffmpeg/openplayx_ffmpeg.dart';

void main() {
  test('finds a shifted repeat and tolerates small fingerprint errors', () {
    final random = Random(41);
    List<int> noise(int n) => List.generate(n, (_) => random.nextInt(1 << 32));
    final theme = noise(200);
    final a = AudioFingerprint([...noise(53), ...theme, ...noise(40)]);
    final b = AudioFingerprint([
      ...noise(104),
      ...theme.map((w) => w ^ 3),
      ...noise(50),
    ]);
    final match = AudioFingerprintMatcher.match(a, b)!;
    expect(match.startMs, a.timeMs(53));
    expect(match.otherStartMs, b.timeMs(104));
    expect(match.endMs, a.timeMs(253) + 2600);
    expect(match.confidence, greaterThan(.9));
  });

  test(
    'silence, a constant tone and unrelated content cannot form suggestions',
    () {
      final a = AudioFingerprint(List.filled(300, 0x12345678));
      expect(AudioFingerprintMatcher.match(a, a), isNull);
      final random = Random(8);
      final b = AudioFingerprint(
        List.generate(300, (_) => random.nextInt(1 << 32)),
      );
      final c = AudioFingerprint(
        List.generate(300, (_) => random.nextInt(1 << 32)),
      );
      expect(AudioFingerprintMatcher.match(b, c), isNull);
    },
  );

  test('matches shorter than the configured minimum are omitted', () {
    final random = Random(2);
    final a = AudioFingerprint(
      List.generate(60, (_) => random.nextInt(1 << 32)),
    );
    expect(AudioFingerprintMatcher.match(a, a), isNull);
  });
}
