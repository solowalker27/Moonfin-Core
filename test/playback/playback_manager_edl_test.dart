import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:playback_core/playback_core.dart';

Duration _seconds(int value) => Duration(seconds: value);
Duration _milliseconds(int value) => Duration(milliseconds: value);

Map<String, dynamic> _item(String id) => {'Id': id, 'Type': 'Movie'};

class _Movie {
  const _Movie(this.id, this.runtime);

  final String id;
  final Duration runtime;
}

class _EdlBackend extends Fake implements PlayerBackend, EdlMuteBackend {
  final _positions = StreamController<Duration>.broadcast(sync: true);
  final _playing = StreamController<bool>.broadcast(sync: true);
  final _buffering = StreamController<bool>.broadcast(sync: true);
  final List<({String url, Duration start, bool muted})> opened = [];
  final List<Map<String, dynamic>> openedPayloads = [];
  final List<Duration> seeks = [];
  final List<bool> muteChanges = [];
  final List<bool> transportChanges = [];
  void Function()? onResume;
  void Function()? onSeek;
  Completer<void>? seekGate;
  bool ignoreSeeks = false;
  bool wholeMillisecondPositions = false;
  bool edlMuted = false;

  @override
  Duration position = Duration.zero;

  @override
  bool isPlaying = false;

  @override
  bool get playWhenReady => isPlaying;

  @override
  Duration get duration => _seconds(120);

  @override
  Duration get buffer => Duration.zero;

  @override
  bool isBuffering = false;

  @override
  double playbackSpeed = 1;

  @override
  Stream<Duration> get positionStream => _positions.stream;

  @override
  Stream<Duration> get durationStream => const Stream.empty();

  @override
  Stream<Duration> get bufferStream => const Stream.empty();

  @override
  Stream<bool> get playingStream => _playing.stream;

  @override
  Stream<bool> get bufferingStream => _buffering.stream;

  @override
  Stream<bool> get completedStream => const Stream.empty();

  @override
  Stream<Map<String, dynamic>>? get errorStream => null;

  @override
  bool get supportsRuntimeTrackSelection => false;

  @override
  bool get canRenderBitmapSubtitles => false;

  @override
  bool get requiresStartupMediaReadyCheck => false;

  @override
  bool get nativelyHandlesStartPosition => true;

  @override
  Map<String, dynamic> getDeviceProfile({
    bool useProgressiveTranscode = false,
  }) => {};

  @override
  Future<void> play(
    dynamic mediaItem, {
    Duration startPosition = Duration.zero,
  }) async {
    final payload = mediaItem as Map<String, dynamic>;
    openedPayloads.add(Map<String, dynamic>.from(payload));
    edlMuted = payload['edlMuted'] == true;
    opened.add((url: payload['url'], start: startPosition, muted: edlMuted));
    emitPosition(_backendPosition(startPosition));
    emitPlaying(payload['autoPlay'] != false);
  }

  void emitPosition(Duration value) {
    position = value;
    _positions.add(value);
  }

  void emitBuffering(bool value) {
    isBuffering = value;
    _buffering.add(value);
  }

  Duration _backendPosition(Duration value) => wholeMillisecondPositions
      ? Duration(milliseconds: value.inMilliseconds)
      : value;

  void emitPlaying(bool value) {
    isPlaying = value;
    _playing.add(value);
  }

  @override
  Future<void> seekTo(Duration position) async {
    seeks.add(position);
    final gate = seekGate;
    if (gate != null) await gate.future;
    if (!ignoreSeeks) emitPosition(_backendPosition(position));
    onSeek?.call();
  }

  @override
  Future<void> setPlaybackSpeed(double speed) async => playbackSpeed = speed;

  @override
  Future<void> pause() async {
    transportChanges.add(false);
    emitPlaying(false);
  }

  @override
  Future<void> resume() async {
    transportChanges.add(true);
    emitPlaying(true);
    onResume?.call();
  }

  @override
  Future<void> stop() async => emitPlaying(false);

  @override
  Future<void> setSubtitleRendererMode(SubtitleRendererMode mode) async {}

  @override
  Future<void> waitForTracksReady() async {}

  @override
  Future<void> setEdlMuted(bool muted) async {
    edlMuted = muted;
    muteChanges.add(muted);
  }

  @override
  void dispose() {
    unawaited(_positions.close());
    unawaited(_playing.close());
    unawaited(_buffering.close());
  }
}

class _EdlResolver extends MediaStreamResolver {
  Duration offset = Duration.zero;

  @override
  Future<StreamResolutionResult> resolve(
    dynamic mediaItem, {
    Map<String, dynamic>? deviceProfile,
    int? maxStreamingBitrate,
    int? audioStreamIndex,
    int? subtitleStreamIndex,
    int? startTimeTicks,
    String? mediaSourceId,
    bool enableDirectPlay = true,
    bool enableDirectStream = true,
    bool enableTranscoding = true,
  }) async {
    final id = MediaStreamResolver.extractItemId(mediaItem);
    return StreamResolutionResult(
      streamUrl: 'https://example.test/$id',
      mediaSourceId: 'resolved-$id',
      playSessionId: 'session-$id',
      playMethod: StreamPlayMethod.directStream,
      timelineOffset: offset,
    );
  }
}

class _TimelineBackend extends _EdlBackend implements EdlTimelineBackend {
  EdlPlaybackPolicy? policy;
  Duration timelineOffset = Duration.zero;
  Completer<void>? detachGate;
  Object? initializationFailure;
  final timelineChanges = <EdlPlaybackPolicy?>[];

  @override
  Future<void> play(
    dynamic mediaItem, {
    Duration startPosition = Duration.zero,
  }) async {
    final payload = mediaItem as Map<String, dynamic>;
    policy = payload['edlPolicy'] as EdlPlaybackPolicy?;
    timelineOffset = payload['edlTimelineOffset'] as Duration? ?? Duration.zero;
    await super.play(mediaItem, startPosition: startPosition);
  }

  @override
  Future<void> setEdlTimeline(
    EdlPlaybackPolicy? policy, {
    Duration timelineOffset = Duration.zero,
  }) async {
    final failure = initializationFailure;
    if (policy != null && failure != null) throw failure;
    final gate = detachGate;
    if (policy == null && gate != null) await gate.future;
    this.policy = policy;
    this.timelineOffset = timelineOffset;
    timelineChanges.add(policy);
  }
}

class _FallbackTimelineBackend extends _TimelineBackend
    implements EdlTimelineFallbackBackend {}

void main() {
  late PlaybackManager manager;
  late _EdlBackend backend;
  late _EdlResolver resolver;

  void createManager({Duration Function()? edlClock, _EdlBackend? renderer}) {
    backend = renderer ?? _EdlBackend();
    resolver = _EdlResolver();
    manager = PlaybackManager(edlClock: edlClock)
      ..setBackend(backend)
      ..setResolver(resolver);
    addTearDown(manager.dispose);
  }

  void loadEdl(String text) {
    manager.setEdlLoader((_, _) async => EdlPlaybackPolicy.parse(text));
  }

  Future<void> play({int start = 0, bool autoPlay = true}) => manager.playItems(
    [_item('movie')],
    startPosition: _seconds(start),
    autoPlay: autoPlay,
  );

  group('a mute shorter than the position reporting interval', () {
    const shortMute = '10.050 10.120 mute';

    Future<void> start(
      WidgetTester tester, {
      String edits = shortMute,
      _EdlBackend? renderer,
    }) async {
      final clock = tester.binding.clock;
      final epoch = clock.now();
      createManager(
        edlClock: () => clock.now().difference(epoch),
        renderer: renderer,
      );
      manager.clock = clock.now;
      loadEdl(edits);
      await play(start: 10);
    }

    testWidgets('both edges fire between reports 250 ms apart', (tester) async {
      await start(tester);

      await tester.pump(_milliseconds(49));
      expect(backend.muteChanges, isEmpty);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(68));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true, false]);

      await tester.pump(_milliseconds(129));
      backend.emitPosition(_milliseconds(10250));
      await tester.pump();
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    testWidgets('a timeline renderer retains both software fallback edges', (
      tester,
    ) async {
      final renderer = _FallbackTimelineBackend();
      await start(tester, renderer: renderer);
      expect(renderer.policy?.muteRanges, hasLength(1));

      await tester.pump(_milliseconds(51));
      expect(renderer.muteChanges, [true]);
      await tester.pump(_milliseconds(70));
      expect(renderer.muteChanges, [true, false]);
      expect(renderer.policy, isNotNull);
      await manager.stop();
      expect(renderer.policy, isNull);
    });

    testWidgets('a delayed position report does not undo an applied edge', (
      tester,
    ) async {
      await start(tester);

      await tester.pump(_milliseconds(55));
      expect(backend.muteChanges, [true]);
      backend.emitPosition(_milliseconds(10045));
      await tester.pump();
      expect(backend.muteChanges, [true]);

      await tester.pump(_milliseconds(195));
      backend.emitPosition(_milliseconds(10250));
      await tester.pump();
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    testWidgets('at 2× a delayed report can lag more than 150 ms of media', (
      tester,
    ) async {
      await start(tester, edits: '10.200 10.270 mute');
      await manager.setPlaybackSpeed(2);

      await tester.pump(_milliseconds(102));
      expect(backend.muteChanges, [true]);
      backend.emitPosition(_milliseconds(10005));
      await tester.pump();
      expect(backend.muteChanges, [true]);

      await tester.pump(_milliseconds(148));
      backend.emitPosition(_milliseconds(10500));
      await tester.pump();
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    testWidgets('a change to 2× retimes both pending edges', (tester) async {
      await start(tester);

      await tester.pump(_milliseconds(20));
      await manager.setPlaybackSpeed(2);
      await tester.pump(_milliseconds(14));
      expect(backend.muteChanges, isEmpty);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(33));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    for (final fromManager in [true, false]) {
      final action = fromManager ? 'a manager pause' : 'a backend pause';
      testWidgets('$action cancels a pending start until playback resumes', (
        tester,
      ) async {
        await start(tester);

        await tester.pump(_milliseconds(30));
        if (fromManager) {
          await manager.pause();
        } else {
          backend.emitPlaying(false);
        }
        await tester.pump(_milliseconds(250));
        expect(backend.muteChanges, isEmpty);

        if (fromManager) {
          await manager.resume();
        } else {
          backend.emitPlaying(true);
        }
        await tester.pump(_milliseconds(19));
        expect(backend.muteChanges, isEmpty);
        await tester.pump(_milliseconds(2));
        expect(backend.muteChanges, [true]);
        await tester.pump(_milliseconds(70));
        expect(backend.muteChanges, [true, false]);
        await manager.stop();
      });
    }

    testWidgets('buffering holds a mute until playback leaves the range', (
      tester,
    ) async {
      await start(tester);

      await tester.pump(_milliseconds(55));
      expect(backend.muteChanges, [true]);
      backend.emitBuffering(true);
      await tester.pump(_milliseconds(250));
      expect(backend.muteChanges, [true]);

      backend.emitBuffering(false);
      await tester.pump();
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(64));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    testWidgets('a seek replaces pending edges with the new position', (
      tester,
    ) async {
      await start(tester, edits: '$shortMute\n20.075 20.145 mute');

      await tester.pump(_milliseconds(30));
      final landing = Completer<void>();
      backend.seekGate = landing;
      final seek = manager.seekTo(_seconds(20));
      await tester.pump(_milliseconds(250));
      expect(backend.muteChanges, isEmpty);

      landing.complete();
      await seek;
      await tester.pump(_milliseconds(74));
      expect(backend.muteChanges, isEmpty);
      await tester.pump(_milliseconds(2));
      expect(backend.muteChanges, [true]);
      await tester.pump(_milliseconds(70));
      expect(backend.muteChanges, [true, false]);
      await manager.stop();
    });

    testWidgets('an old timer cannot mute a replacement item', (tester) async {
      await start(tester);

      await tester.pump(_milliseconds(30));
      manager.setEdlLoader((_, _) async => null);
      await manager.playItems([_item('replacement')]);
      await tester.pump(_milliseconds(250));
      expect(backend.muteChanges, isEmpty);
      expect(backend.opened.last.muted, isFalse);
      await manager.stop();
    });
  });

  group('a renderer that owns the mute timeline', () {
    late _TimelineBackend timeline;

    setUp(() {
      timeline = _TimelineBackend();
      createManager(renderer: timeline);
    });

    test(
      'receives the full policy and original media timeline offset',
      () async {
        resolver.offset = _seconds(30);
        loadEdl('42.030 42.060 mute');

        await play(start: 40);

        expect(timeline.policy, isNotNull);
        expect(timeline.timelineOffset, _seconds(30));
        expect(timeline.policy!.shouldMuteAt(_milliseconds(42045)), isTrue);
        expect(timeline.opened.single.start, _seconds(10));
        timeline.emitPosition(_milliseconds(12045));
        await Future<void>.delayed(Duration.zero);
        expect(timeline.muteChanges, isEmpty);
        await manager.stop();
        expect(timeline.policy, isNull);
      },
    );

    test(
      'cuts remain enforced while the renderer schedules mute ranges',
      () async {
        loadEdl('5 10 cut\n10.030 10.060 mute');
        await play();

        await manager.seekTo(_seconds(6));

        expect(timeline.seeks, [_seconds(10)]);
        expect(timeline.policy, isNotNull);
        expect(timeline.muteChanges, isEmpty);
        await manager.stop();
      },
    );

    test(
      'coordinated playback detaches and restores the renderer timeline',
      () async {
        loadEdl('10.030 10.060 mute');
        await play();
        final original = timeline.policy;

        manager.setTransportInterceptor((_, {position}) async => true);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.policy, isNull);

        manager.setTransportInterceptor(null);
        await Future<void>.delayed(Duration.zero);
        expect(timeline.policy, same(original));
        await manager.stop();
      },
    );

    test(
      'an old asynchronous detach cannot clear a reattached timeline',
      () async {
        loadEdl('10.030 10.060 mute');
        await play();
        final original = timeline.policy;
        final release = Completer<void>();
        timeline.detachGate = release;

        manager.setTransportInterceptor((_, {position}) async => true);
        manager.setTransportInterceptor(null);
        await Future<void>.delayed(Duration.zero);
        release.complete();
        await Future<void>.delayed(Duration.zero);

        expect(timeline.policy, same(original));
        await manager.stop();
      },
    );

    for (final playAnyway in [false, true]) {
      test(
        'renderer initialization failure honors play anyway = $playAnyway',
        () async {
          final failure = StateError('Audio processing unavailable.');
          timeline.initializationFailure = failure;
          final failures = <Object>[];
          manager.setEdlErrorDecider((error) async {
            failures.add(error);
            return playAnyway;
          });
          loadEdl('0 10 cut\n15.030 15.060 mute');

          await play();

          expect(failures, [same(failure)]);
          expect(timeline.opened, hasLength(playAnyway ? 1 : 0));
          if (playAnyway) {
            expect(timeline.opened.single.start, Duration.zero);
            expect(timeline.openedPayloads.single['edlPolicy'], isNull);
            expect(timeline.policy, isNull);
            await manager.stop();
          }
        },
      );
    }
  });

  test(
    'a timeline renderer with fallback retains manager mute transitions',
    () async {
      final timeline = _FallbackTimelineBackend();
      createManager(renderer: timeline);
      loadEdl('5 10 mute');
      await play();

      expect(timeline.policy, isNotNull);
      timeline.emitPosition(_seconds(6));
      await Future<void>.delayed(Duration.zero);
      expect(timeline.muteChanges, [true]);

      timeline.emitPosition(_seconds(10));
      await Future<void>.delayed(Duration.zero);
      expect(timeline.muteChanges, [true, false]);
      await manager.stop();
      expect(timeline.policy, isNull);
    },
  );

  group('playback with an EDL', () {
    setUp(createManager);

    test(
      'loads the resolved version before opening outside a startup cut',
      () async {
        final requests = <(String, String?)>[];
        manager.setEdlLoader((item, version) async {
          requests.add((item, version));
          return EdlPlaybackPolicy.parse('0 4 cut\n4 8 commercial\n8 10 mute');
        });

        await manager.playItems([_item('movie')], mediaSourceId: 'requested');

        expect(requests, [('movie', 'resolved-movie')]);
        expect(backend.opened.single.start, _seconds(8));
        expect(backend.opened.single.muted, isTrue);
      },
    );

    test('skips an observed cut on the media timeline and resumes', () async {
      resolver.offset = _seconds(30);
      loadEdl('42 47 cut\n47 49 mute');
      await play(start: 40);
      final resumed = Completer<void>();
      backend.onResume = resumed.complete;

      backend.emitPosition(_seconds(12));
      await resumed.future.timeout(_seconds(3));

      expect(backend.seeks, [_seconds(17)]);
      expect(backend.transportChanges, [false, true]);
      expect(backend.edlMuted, isTrue);
      await Future<void>.delayed(Duration.zero);
      backend.emitPosition(_seconds(19));
      await Future<void>.delayed(Duration.zero);
      expect(backend.muteChanges, [true, false]);
    });

    test('explicit seeks into a cut stop at its end and stay paused', () async {
      loadEdl('5 10 cut\n10 15 mute');
      await play(autoPlay: false);

      await manager.seekTo(_seconds(6));

      expect(backend.seeks, [_seconds(10)]);
      expect(backend.edlMuted, isTrue);
      expect(backend.isPlaying, isFalse);
    });

    test(
      'fractional cut ends land outside the cut on millisecond players',
      () async {
        backend.wholeMillisecondPositions = true;
        loadEdl('0 4.000123 cut\n8 10.000123 cut');

        await play();
        expect(backend.position, const Duration(milliseconds: 4001));

        await manager.seekTo(_seconds(9));
        expect(backend.position, const Duration(milliseconds: 10001));
        expect(backend.isPlaying, isTrue);
      },
    );

    test('a paused seek out of a mute restores audio immediately', () async {
      loadEdl('5 10 mute');
      await play(start: 6, autoPlay: false);
      expect(backend.edlMuted, isTrue);

      await manager.seekTo(_seconds(12));

      expect(backend.edlMuted, isFalse);
      expect(backend.isPlaying, isFalse);
    });

    test(
      'a viewer seek during an automatic cut restores play intent',
      () async {
        loadEdl('5 10 cut');
        await play();
        final automaticSeek = Completer<void>();
        backend.onSeek = () {
          backend.onSeek = null;
          automaticSeek.complete();
        };
        backend.emitPosition(_seconds(6));
        await automaticSeek.future.timeout(_seconds(3));

        await manager.seekTo(_seconds(20));

        expect(backend.seeks, [_seconds(10), _seconds(20)]);
        expect(backend.position, _seconds(20));
        expect(backend.isPlaying, isTrue);
      },
    );

    test(
      'advancing the queue clears the old mute and loads the next edit',
      () async {
        final requests = <String>[];
        manager.setEdlLoader((item, _) async {
          requests.add(item);
          return EdlPlaybackPolicy.parse(
            item == 'first' ? '0 10 mute' : '0 4 cut',
          );
        });
        await manager.playItems([_item('first'), _item('second')]);
        expect(backend.edlMuted, isTrue);

        await manager.nextInQueue();

        expect(requests, ['first', 'second']);
        expect(backend.opened.last.start, _seconds(4));
        expect(backend.edlMuted, isFalse);
      },
    );

    test(
      'starting inside a final cut completes without opening the video',
      () async {
        loadEdl('80 125 cut');
        final ended = manager.sessionEndedStream.first;

        await manager.playItems([
          _Movie('movie', _seconds(120)),
        ], startPosition: _seconds(90));
        await ended.timeout(_seconds(3));

        expect(backend.opened, isEmpty);
        expect(manager.state.position, _seconds(120));
      },
    );

    test('an old edit response cannot replace the current item', () async {
      final firstRequested = Completer<void>();
      final firstResponse = Completer<EdlPlaybackPolicy?>();
      manager.setEdlLoader((item, _) async {
        if (item == 'first') {
          firstRequested.complete();
          return firstResponse.future;
        }
        return null;
      });
      final firstPlay = manager.playItems([_item('first')]);
      await firstRequested.future.timeout(_seconds(3));
      await manager.playItems([_item('second')]);
      firstResponse.complete(EdlPlaybackPolicy.parse('0 50 mute'));
      await firstPlay;

      expect(backend.opened.single.url, 'https://example.test/second');
      expect(backend.edlMuted, isFalse);
    });

    for (final playAnyway in [true, false]) {
      test(
        'honors play anyway = $playAnyway after edit lookup fails',
        () async {
          final failure = StateError('The EDL could not be loaded.');
          final seen = <Object>[];
          manager.setEdlLoader((_, _) async => throw failure);
          manager.setEdlErrorDecider((error) async {
            seen.add(error);
            return playAnyway;
          });

          await play();

          expect(seen, [same(failure)]);
          expect(backend.opened, hasLength(playAnyway ? 1 : 0));
        },
      );
    }

    test('canceling an old error prompt leaves the new item playing', () async {
      final firstPrompt = Completer<void>();
      final firstDecision = Completer<bool>();
      manager.setEdlLoader((item, _) async {
        if (item == 'first') throw StateError('The EDL could not be loaded.');
        return null;
      });
      manager.setEdlErrorDecider((_) {
        firstPrompt.complete();
        return firstDecision.future;
      });
      final firstPlay = manager.playItems([_item('first')]);
      await firstPrompt.future.timeout(_seconds(3));
      await manager.playItems([_item('second')]);
      firstDecision.complete(false);
      await firstPlay;

      expect(backend.opened.single.url, 'https://example.test/second');
      expect(backend.isPlaying, isTrue);
    });

    test('asks once when the player cannot land outside a cut', () async {
      loadEdl('5 10 cut');
      final failures = <Object>[];
      manager.setEdlErrorDecider((error) async {
        failures.add(error);
        return true;
      });
      await play();
      backend.ignoreSeeks = true;
      final resumed = Completer<void>();
      backend.onResume = resumed.complete;

      backend.emitPosition(_seconds(6));
      await resumed.future.timeout(_seconds(4));
      backend.emitPosition(_seconds(8));
      await Future<void>.delayed(Duration.zero);

      expect(failures, hasLength(1));
      expect(backend.seeks, [_seconds(10), _seconds(10)]);
      expect(backend.isPlaying, isTrue);
    });
  });
}
