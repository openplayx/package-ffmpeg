import 'dart:math' as math;
import 'dart:typed_data';

/// Raw fingerprints produced by audio.fingerprint (Chromaprint TEST2).
/// Timing uses the pinned algorithm's exact 1365/11025-second sample hop.
class AudioFingerprint {
  AudioFingerprint(this.words, {this.startMs = 0});
  factory AudioFingerprint.fromBytes(Uint8List bytes, {int startMs = 0}) {
    if (bytes.lengthInBytes % 4 != 0 || bytes.lengthInBytes > 200000) {
      throw const FormatException('Invalid fingerprint length');
    }
    final data = ByteData.sublistView(bytes);
    return AudioFingerprint([
      for (var i = 0; i < bytes.lengthInBytes; i += 4)
        data.getUint32(i, Endian.little),
    ], startMs: startMs);
  }
  final List<int> words;
  final int startMs;
  int timeMs(int index) => startMs + index * 1365 * 1000 ~/ 11025;
}

class FingerprintMatch {
  const FingerprintMatch(
    this.startMs,
    this.endMs,
    this.otherStartMs,
    this.otherEndMs,
    this.confidence,
  );
  final int startMs, endMs, otherStartMs, otherEndMs;
  final double confidence;
}

/// Finds a sustained repeat; silence/constant tones cannot create a match.
/// Run on an isolate for season batches. Inputs are bounded to ten minutes.
abstract final class AudioFingerprintMatcher {
  static int _bits(int word) {
    var n = word & 0xffffffff, count = 0;
    while (n != 0) {
      n &= n - 1;
      count++;
    }
    return count;
  }

  static FingerprintMatch? match(
    AudioFingerprint a,
    AudioFingerprint b, {
    int minimumMs = 15000,
  }) {
    if (a.words.length > 50000 || b.words.length > 50000 || minimumMs < 1000) {
      throw ArgumentError('Fingerprint matching bounds');
    }
    final minimum = (minimumMs * 11025 / (1365 * 1000)).ceil();
    if (a.words.length < minimum || b.words.length < minimum) return null;
    final anchors = <int, List<int>>{};
    for (var j = 0; j < b.words.length; j++) {
      for (var band = 0; band < 4; band++) {
        final key = band * 256 + ((b.words[j] >> (8 * band)) & 255);
        final bucket = anchors.putIfAbsent(key, () => []);
        if (bucket.length < 128) bucket.add(j);
      }
    }
    final votes = <int, int>{};
    for (var i = 0; i < a.words.length; i += 4) {
      for (var band = 0; band < 4; band++) {
        final key = band * 256 + ((a.words[i] >> (8 * band)) & 255);
        for (final j in anchors[key] ?? const <int>[]) {
          if (_bits(a.words[i] ^ b.words[j]) > 6) continue;
          final offset = j - i;
          votes[offset] = (votes[offset] ?? 0) + 1;
        }
      }
    }
    final offsets = votes.keys.toList()
      ..sort((x, y) => votes[y]!.compareTo(votes[x]!));
    FingerprintMatch? best;
    var bestLength = 0;
    // Anchors are sampled every four words; inspect adjacent alignments too.
    final candidates = <int>{
      for (final offset in offsets.take(24))
        for (var delta = -3; delta <= 3; delta++) offset + delta,
    };
    for (final offset in candidates) {
      final from = math.max(0, -offset);
      final to = math.min(a.words.length, b.words.length - offset);
      var start = from, lastGood = from - 1, misses = 0, distance = 0;
      void consider() {
        final length = lastGood - start + 1;
        if (length < minimum || length <= bestLength) return;
        final words = a.words.sublist(start, lastGood + 1);
        if (words.toSet().length < 12) return;
        final variation =
            words.reduce((x, y) => x | y) ^ words.reduce((x, y) => x & y);
        if (_bits(variation) < 10) return;
        bestLength = length;
        best = FingerprintMatch(
          a.timeMs(start),
          a.timeMs(lastGood + 1) + 2600,
          b.timeMs(start + offset),
          b.timeMs(lastGood + offset + 1) + 2600,
          (1 - distance / (32 * length)).clamp(0.0, 1.0),
        );
      }

      for (var i = from; i < to; i++) {
        final d = _bits(a.words[i] ^ b.words[i + offset]);
        if (d <= 6) {
          if (lastGood < start) start = i;
          lastGood = i;
          misses = 0;
          distance += d;
        } else if (++misses > 2) {
          consider();
          start = i + 1;
          lastGood = i;
          misses = 0;
          distance = 0;
        }
      }
      consider();
    }
    return best;
  }
}
