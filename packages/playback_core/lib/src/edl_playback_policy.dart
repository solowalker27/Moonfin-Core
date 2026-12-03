import 'dart:convert';

/// Loads edits for the specific media version selected for playback.
typedef EdlPlaybackLoader = Future<EdlPlaybackPolicy?> Function(
  String itemId,
  String? mediaSourceId,
);

typedef _EdlRange = ({Duration start, Duration end});

/// A Simple EDL timeline. Cut and commercial rows skip playback, mute rows
/// silence it, and scene markers require no playback action.
class EdlPlaybackPolicy {
  // Keep microsecond positions exactly representable on native and web.
  static const _maximumSeconds = 9007199254.740991;
  static final _whitespace = RegExp(r'\s+');

  final List<_EdlRange> _cuts;
  final List<_EdlRange> _mutes;

  EdlPlaybackPolicy._(this._cuts, this._mutes);

  bool get hasActions => _cuts.isNotEmpty || hasMuteActions;
  bool get hasMuteActions => _mutes.isNotEmpty;

  /// Merged, ordered half-open mute ranges on the media timeline.
  List<({Duration start, Duration end})> get muteRanges =>
      List.unmodifiable(_mutes);

  /// Returns the end of the contiguous cut containing [position], if any.
  Duration? skipTargetAt(Duration position) => _rangeAt(_cuts, position)?.end;

  bool shouldMuteAt(Duration position) => _rangeAt(_mutes, position) != null;

  /// The next point at which the mute state changes on the media timeline.
  Duration? nextMuteBoundaryAfter(Duration position) {
    final range = _firstRangeEndingAfter(_mutes, position);
    if (range == null) return null;
    return position < range.start ? range.start : range.end;
  }

  factory EdlPlaybackPolicy.parse(String text) {
    final cuts = <_EdlRange>[];
    final mutes = <_EdlRange>[];
    var lineNumber = 0;
    for (final rawLine in const LineSplitter().convert(text)) {
      lineNumber++;
      final line = rawLine.trim();
      if (line.isEmpty ||
          line.startsWith('#') ||
          line.startsWith(';') ||
          line.startsWith('//')) {
        continue;
      }

      final fields = line.split(_whitespace);
      if (fields.length < 3) {
        throw FormatException(
          'EDL line $lineNumber needs a start, end and action.',
        );
      }
      final start = _parseTime(fields[0], 'start', lineNumber);
      final end = _parseTime(fields[1], 'end', lineNumber);
      if (end <= start) {
        throw FormatException('EDL line $lineNumber must end after it starts.');
      }
      final range = (start: _toDuration(start), end: _toDuration(end));
      switch (fields[2].toLowerCase()) {
        case '0' || 'cut' || '3' || 'commercial':
          if (range.start < range.end) cuts.add(range);
        case '1' || 'mute':
          if (range.start < range.end) mutes.add(range);
        case '2' || 'scene':
          break;
        default:
          throw FormatException(
            'EDL line $lineNumber has an unsupported action.',
          );
      }
    }

    return EdlPlaybackPolicy._(_merge(cuts), _merge(mutes));
  }

  static double _parseTime(String field, String name, int lineNumber) {
    final seconds = double.tryParse(field);
    if (seconds == null ||
        !seconds.isFinite ||
        seconds.abs() >= _maximumSeconds) {
      throw FormatException('EDL line $lineNumber has an invalid $name time.');
    }
    return seconds;
  }

  static Duration _toDuration(double seconds) => Duration(
    microseconds: (seconds * Duration.microsecondsPerSecond).round(),
  );

  static List<_EdlRange> _merge(List<_EdlRange> ranges) {
    ranges.sort((a, b) => a.start.compareTo(b.start));
    final merged = <_EdlRange>[];
    for (final range in ranges) {
      if (merged.isEmpty || merged.last.end < range.start) {
        merged.add(range);
      } else if (merged.last.end < range.end) {
        merged.last = (start: merged.last.start, end: range.end);
      }
    }
    return merged;
  }

  static _EdlRange? _rangeAt(List<_EdlRange> ranges, Duration position) {
    final range = _firstRangeEndingAfter(ranges, position);
    return range != null && position >= range.start ? range : null;
  }

  static _EdlRange? _firstRangeEndingAfter(
    List<_EdlRange> ranges,
    Duration position,
  ) {
    var low = 0;
    var high = ranges.length;
    while (low < high) {
      final middle = low + (high - low) ~/ 2;
      if (position >= ranges[middle].end) {
        low = middle + 1;
      } else {
        high = middle;
      }
    }
    return low < ranges.length ? ranges[low] : null;
  }
}
