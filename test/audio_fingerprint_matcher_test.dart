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
    expect(match.endMs, a.timeMs(253) + 1600);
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

  group('silence', () {
    const silence = 0x256df977;
    final random = Random(5);
    List<int> noise(int n) => List.generate(n, (_) => random.nextInt(1 << 32));
    List<int> still(int n) => List.filled(n, silence);

    test('does not make a short repeat long enough', () {
      // A distributor's logo: 12 s of sound, then 20 s of nothing.
      final logo = [...noise(94), ...still(160)];
      final a = AudioFingerprint([...logo, ...noise(200)]);
      final b = AudioFingerprint([...logo, ...noise(200)]);
      expect(AudioFingerprintMatcher.match(a, b), isNull);
    });

    test('around a repeat is not part of it', () {
      final theme = noise(200);
      AudioFingerprint episode() => AudioFingerprint([
        ...noise(50),
        ...still(40),
        ...theme,
        ...still(100),
        ...noise(50),
      ]);
      final a = episode();
      final match = AudioFingerprintMatcher.match(a, episode())!;
      // The first word with sound has it at the end of its window.
      expect(match.startMs, a.timeMs(90) + 2600);
      expect(match.endMs, a.timeMs(290));
    });

    test('for a moment inside a repeat does not split it', () {
      final theme = [...noise(90), ...still(15), ...noise(90)];
      final a = AudioFingerprint([...noise(30), ...theme, ...noise(30)]);
      final b = AudioFingerprint([...noise(70), ...theme, ...noise(30)]);
      final match = AudioFingerprintMatcher.match(a, b)!;
      expect(match.startMs, a.timeMs(30));
      expect(match.endMs, a.timeMs(225) + 1600);
    });
  });

  test('a noisy second in an old recording does not end the repeat', () {
    final random = Random(6);
    List<int> noise(int n) => List.generate(n, (_) => random.nextInt(1 << 32));
    final theme = noise(300);
    final a = AudioFingerprint([...noise(40), ...theme, ...noise(60)]);
    List<int> worn(int mask) => [
      for (final (i, w) in theme.indexed) i >= 150 && i < 158 ? w ^ mask : w,
    ];
    AudioFingerprint other(int mask) =>
        AudioFingerprint([...noise(80), ...worn(mask), ...noise(60)]);
    final noisy = AudioFingerprintMatcher.match(a, other(0xff))!;
    expect(noisy.startMs, a.timeMs(40));
    expect(noisy.endMs, a.timeMs(340) + 1600);
    // Another sound for as long does end it.
    final cut = AudioFingerprintMatcher.match(a, other(0xffff))!;
    expect(cut.endMs - cut.startMs, lessThan(22000));
  });
}
