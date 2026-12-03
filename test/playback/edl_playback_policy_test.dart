import 'package:flutter_test/flutter_test.dart';
import 'package:playback_core/playback_core.dart';

void main() {
  test('accepts Editarr exports, mixed line endings, and action spellings', () {
    final policy = EdlPlaybackPolicy.parse(
      '\uFEFF## Editarr Simple EDL\r\n'
      '  ; note\n'
      ' // note\r'
      '\t+0.5\t1.5e0\t0 trailing words\n'
      '.5 1. MUTE\n'
      '2 3 2\n'
      '3 4 Scene\n'
      '4 5 3\n'
      '5 6 CuT\n'
      '6 7 commercial\n'
      '-2 0.25 1\n',
    );

    expect(policy.hasActions, isTrue);
    expect(policy.shouldMuteAt(Duration.zero), isTrue);
    expect(policy.shouldMuteAt(const Duration(milliseconds: 250)), isFalse);
    expect(
      policy.skipTargetAt(const Duration(milliseconds: 500)),
      const Duration(milliseconds: 1500),
    );
    expect(policy.shouldMuteAt(const Duration(milliseconds: 999)), isTrue);
    expect(policy.shouldMuteAt(const Duration(seconds: 1)), isFalse);
    expect(policy.skipTargetAt(const Duration(seconds: 3)), isNull);
    expect(
      policy.skipTargetAt(const Duration(seconds: 4)),
      const Duration(seconds: 7),
    );
  });

  test('merges unordered overlapping and adjacent cuts transitively', () {
    final policy = EdlPlaybackPolicy.parse(
      '20 25 commercial\n'
      '5 10 cut\n'
      '15 20 3\n'
      '9 16 0\n'
      '26 30 cut\n',
    );

    expect(policy.skipTargetAt(const Duration(milliseconds: 4999)), isNull);
    expect(
      policy.skipTargetAt(const Duration(seconds: 5)),
      const Duration(seconds: 25),
    );
    expect(
      policy.skipTargetAt(const Duration(seconds: 13)),
      const Duration(seconds: 25),
    );
    expect(policy.skipTargetAt(const Duration(seconds: 25)), isNull);
    expect(
      policy.skipTargetAt(const Duration(seconds: 26)),
      const Duration(seconds: 30),
    );
  });

  test('keeps overlapping mute ranges active through their latest end', () {
    final policy = EdlPlaybackPolicy.parse('2 3 mute\n1 2.5 1\n3 4 1');

    expect(policy.shouldMuteAt(const Duration(milliseconds: 999)), isFalse);
    expect(policy.shouldMuteAt(const Duration(seconds: 1)), isTrue);
    expect(policy.shouldMuteAt(const Duration(milliseconds: 2500)), isTrue);
    expect(policy.shouldMuteAt(const Duration(seconds: 3)), isTrue);
    expect(policy.shouldMuteAt(const Duration(seconds: 4)), isFalse);
    expect(policy.skipTargetAt(const Duration(seconds: 3)), isNull);
  });

  test('empty exports and scene markers require no playback changes', () {
    for (final text in ['', '# no edits\n\n', '0 1 2\n1 2 scene']) {
      final policy = EdlPlaybackPolicy.parse(text);
      expect(policy.hasActions, isFalse);
      expect(policy.skipTargetAt(Duration.zero), isNull);
      expect(policy.shouldMuteAt(Duration.zero), isFalse);
    }
  });

  for (final badLine in [
    '0 1',
    '0,5 1 mute',
    '1 1 cut',
    '2 1 cut',
    '/ 0 1 3',
    '0 1 skip',
    '0 1 4',
    'NaN 1 cut',
    '0 Infinity mute',
    '0 1e99 cut',
  ]) {
    test('rejects the whole EDL when a later row is invalid ($badLine)', () {
      expect(
        () => EdlPlaybackPolicy.parse('# export\r\n0 1 1\r$badLine'),
        throwsA(isA<FormatException>()),
      );
    });
  }
}
