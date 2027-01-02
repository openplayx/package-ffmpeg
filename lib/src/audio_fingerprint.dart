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

/// Finds a sustained repeat. Silence and constant tones are the same in every
/// file: they neither create a match, nor lengthen it, nor end one.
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

  /// Audio that one word covers, past the hop to the next.
  static const _windowMs = 2600;

  /// The last word that matches may have up to a second of what follows in it.
  /// To end early shows a moment more of the titles; late would cut the story.
  static const _tailMs = _windowMs - 1000;

  /// Words of a run this long (1 s) that do not change are silence or a tone.
  static const _stillRun = 8;

  /// Silence inside a repeat may last this many words (3 s, and the window).
  static const _stillGap = 24;

  /// Words that differ by more bits than this have nothing in common. Those
  /// between it and a good match are noise of old or recompressed sound.
  static const _noisyBits = 10;

  /// How many words in a row may be noisy inside a repeat (1.5 s).
  static const _noisyGap = 12;

  static List<bool> _still(List<int> words) {
    final still = List.filled(words.length, false);
    for (var i = 0, next = 0; i < words.length; i = next) {
      while (next < words.length && words[next] == words[i]) {
        next++;
      }
      if (next - i >= _stillRun) still.fillRange(i, next, true);
    }
    return still;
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
    final stillA = _still(a.words), stillB = _still(b.words);
    final anchors = <int, List<int>>{};
    for (var j = 0; j < b.words.length; j++) {
      if (stillB[j]) continue;
      for (var band = 0; band < 4; band++) {
        final key = band * 256 + ((b.words[j] >> (8 * band)) & 255);
        final bucket = anchors.putIfAbsent(key, () => []);
        if (bucket.length < 128) bucket.add(j);
      }
    }
    final votes = <int, int>{};
    for (var i = 0; i < a.words.length; i += 4) {
      if (stillA[i]) continue;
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
      var still = 0, skipped = 0, noisy = 0;
      bool silent(int i) =>
          i >= from && i < to && stillA[i] && stillB[i + offset];
      void consider() {
        // Only what sounds counts.
        final length = lastGood - start + 1 - skipped;
        if (length < minimum || length <= bestLength) return;
        final words = a.words.sublist(start, lastGood + 1);
        if (words.toSet().length < 12) return;
        final variation =
            words.reduce((x, y) => x | y) ^ words.reduce((x, y) => x & y);
        if (_bits(variation) < 10) return;
        bestLength = length;
        // A word is silent only when its whole window is, so next to silence
        // the sound begins a window later and ends with the last word.
        final lead = silent(start - 1) ? _windowMs : 0;
        final tail = silent(lastGood + 1) ? 0 : _tailMs;
        best = FingerprintMatch(
          a.timeMs(start) + lead,
          a.timeMs(lastGood + 1) + tail,
          b.timeMs(start + offset) + lead,
          b.timeMs(lastGood + offset + 1) + tail,
          (1 - distance / (32 * length)).clamp(0.0, 1.0),
        );
      }

      void restart(int i) {
        consider();
        start = i + 1;
        lastGood = i;
        misses = distance = still = skipped = noisy = 0;
      }

      for (var i = from; i < to; i++) {
        if (silent(i)) {
          if (++still > _stillGap) restart(i);
          continue;
        }
        final d = _bits(a.words[i] ^ b.words[i + offset]);
        if (d <= 6) {
          if (lastGood < start) {
            start = i;
          } else {
            skipped += still;
          }
          lastGood = i;
          misses = still = noisy = 0;
          distance += d;
        } else if (++noisy > _noisyGap || d > _noisyBits && ++misses > 2) {
          restart(i);
        }
      }
      consider();
    }
    return best;
  }
}
