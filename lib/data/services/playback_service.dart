import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as path;

import '../model/real_media_tracks.dart';
import 'lifecycle_trace.dart';
import 'media_source_identity.dart';
import 'media_format_policy.dart';
import 'media_metadata_service.dart';
import 'playback_open_coordinator.dart';
import 'queue_progression.dart';
import 'subtitle_delay.dart';
import 'subtitle_file_identity.dart';

/// Owns the single foreground media player session.
class PlaybackService {
  PlaybackService({this.resumePositionForUri, this.listDirectory})
    : _player = Player(
        configuration: const PlayerConfiguration(libass: true, title: 'VPFL'),
      ) {
    _nativeErrorSubscription = _player.stream.error.listen((message) {
      stderr.writeln('VPFL playback error: $message');
      _errorController.add(message);
    });
    _nativePlaylistSubscription = _player.stream.playlist.listen((playlist) {
      if (_directoryQueue == null && !_playlistController.isClosed) {
        _playlistController.add(playlist);
      }
    });
    _completionSubscription = _player.stream.completed.listen((completed) {
      if (completed) {
        unawaited(_onCompleted());
      } else {
        // Seeking or pressing Play at EOF starts another playthrough of the
        // same source without selecting a new queue index.
        _handledCompletionGeneration = -1;
      }
    });
    LifecycleTrace.event(
      'player.create',
      session: sessionId,
      detail: 'object=${identityHashCode(_player)}',
    );
  }

  static int _nextSessionId = 0;
  final int sessionId = ++_nextSessionId;

  final Player _player;
  final Future<Duration?> Function(String uri)? resumePositionForUri;
  final Stream<FileSystemEntity> Function(Directory directory)? listDirectory;
  late final StreamSubscription<String> _nativeErrorSubscription;
  final StreamController<Playlist> _playlistController =
      StreamController<Playlist>.broadcast(sync: true);
  late final StreamSubscription<Playlist> _nativePlaylistSubscription;
  late final StreamSubscription<bool> _completionSubscription;
  final QueueProgression _progression = QueueProgression();
  final StreamController<bool> _shuffleController =
      StreamController<bool>.broadcast(sync: true);
  final StreamController<PlaylistMode> _playlistModeController =
      StreamController<PlaylistMode>.broadcast(sync: true);
  final StreamController<String> _errorController =
      StreamController<String>.broadcast(sync: true);
  final StreamController<int> _sourceOpenController =
      StreamController<int>.broadcast(sync: true);
  Playlist? _directoryQueue;
  ({int generation, Future<void> done})? _directoryScan;
  final PlaybackOpenCoordinator _openCoordinator = PlaybackOpenCoordinator();
  late final VideoController _videoController = _createVideoController();
  bool _videoControllerCreated = false;

  VideoController _createVideoController() {
    _videoControllerCreated = true;
    LifecycleTrace.event('video_controller.create', session: sessionId);
    return VideoController(_player);
  }

  Future<void>? _disposeFuture;
  bool _closed = false;
  int _requestGeneration = 0;
  int _handledCompletionGeneration = -1;
  bool _sourceReady = false;
  bool _progressReady = false;
  int? _previousReadyProgressGeneration;

  /// Progress is held while a new source is loading or its resume seek is
  /// unverified, so startup events cannot erase an existing resume point.
  bool canSaveProgressFor(int generation) =>
      (_progressReady && generation == _requestGeneration) ||
      generation == _previousReadyProgressGeneration;

  void _holdProgressForNewSource() {
    if (_progressReady) {
      _previousReadyProgressGeneration = _requestGeneration;
    }
    _progressReady = false;
  }

  Future<void> _subtitleTail = Future<void>.value();
  final StreamController<int> _subtitleDelayController =
      StreamController<int>.broadcast(sync: true);
  int _subtitleDelayMilliseconds = 0;
  bool _observingSubtitleDelay = false;

  /// Changes whenever a new media source is requested or the player stops.
  int get sourceGeneration => _requestGeneration;

  /// Canonical URI of the ready foreground source, if one is loaded.
  String? get loadedMediaUri {
    if (_closed || !_sourceReady) return null;
    final current = playlist;
    if (current.index < 0 || current.index >= current.medias.length) {
      return null;
    }
    return canonicalMediaUri(current.medias[current.index].uri);
  }

  int get subtitleDelayMilliseconds => _subtitleDelayMilliseconds;
  Stream<int> get subtitleDelayStream => _subtitleDelayController.stream;

  /// The video surface controller consumed by the player UI.
  VideoController get videoController => _videoController;

  /// Whether the current item is playing.
  bool get isPlaying => _player.state.playing;

  /// Whether the current media reached its natural end.
  bool get isCompleted => _player.state.completed;

  /// The current playback position.
  Duration get position => _player.state.position;

  /// The loaded media duration.
  Duration get duration => _player.state.duration;

  /// Whether mpv has produced video dimensions for the current source.
  bool get hasVideoOutput =>
      (_player.state.width ?? 0) > 0 && (_player.state.height ?? 0) > 0;

  /// Current playback rate.
  double get rate => _player.state.rate;

  /// Current volume from 0 to 100.
  double get volume => _player.state.volume;

  /// Whether queue shuffle is enabled.
  bool get shuffle => _progression.shuffle;

  /// Current playlist repeat behavior.
  PlaylistMode get playlistMode => _progression.repeat;
  bool get canNext => _progression.canNext;
  bool get canPrevious => _progression.canPrevious;

  /// Current queue and its selected index.
  Playlist get playlist => _directoryQueue ?? _player.state.playlist;

  /// Available audio, subtitle, and video tracks for the current media.
  Tracks get tracks => _player.state.tracks;

  VideoParams get videoParams => _player.state.videoParams;
  AudioParams get audioParams => _player.state.audioParams;

  /// Currently selected tracks.
  Track get selectedTracks => _player.state.track;

  /// Emits play state changes from the playback engine.
  Stream<bool> get playingStream => _player.stream.playing;

  /// Emits position changes from the playback engine.
  Stream<Duration> get positionStream => _player.stream.position;

  /// Emits duration changes from the playback engine.
  Stream<Duration> get durationStream => _player.stream.duration;

  /// Emits playback-rate changes.
  Stream<double> get rateStream => _player.stream.rate;

  /// Emits volume changes.
  Stream<double> get volumeStream => _player.stream.volume;

  /// Emits shuffle-state changes.
  Stream<bool> get shuffleStream => _shuffleController.stream;

  /// Emits playlist repeat behavior changes.
  Stream<PlaylistMode> get playlistModeStream => _playlistModeController.stream;

  /// Emits queue changes and the active queue index.
  Stream<Playlist> get playlistStream => _playlistController.stream;

  /// Decoder/open errors reported asynchronously by media_kit.
  Stream<String> get errorStream => _errorController.stream;

  /// Emits when a selected source actually starts opening, including replays.
  Stream<int> get sourceOpenStream => _sourceOpenController.stream;

  /// Uses libmpv's null sink for headless video tests with no sound device.
  /// Audio tracks remain discoverable for codec checks in [tracks].
  Future<void> useNullAudioOutput() async {
    final platform = _player.platform;
    if (platform is NativePlayer) {
      await platform.setProperty('ao', 'null');
    }
  }

  /// Emits available track changes for the active media.
  Stream<Tracks> get tracksStream => _player.stream.tracks;
  Stream<VideoParams> get videoParamsStream => _player.stream.videoParams;
  Stream<AudioParams> get audioParamsStream => _player.stream.audioParams;

  /// Native-only diagnostic, queried when the inspector is visible.
  Future<String?> hardwareDecoder() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) return null;
    try {
      final value = await platform.getProperty('hwdec-current');
      return value.isEmpty ? null : value;
    } on Object {
      return null;
    }
  }

  /// Reads one source's state without changing playback or owning its player.
  Future<MediaBackendSnapshot?> metadataSnapshotFor(String uri) async {
    final requested = canonicalMediaUri(uri);
    if (loadedMediaUri != requested) return null;
    final generation = sourceGeneration;
    bool hasVideo() => RealMediaTracks(_player.state.tracks).video.isNotEmpty;
    bool ready() => hasVideo() && _player.state.duration > Duration.zero;
    if (!ready()) {
      final changed = Completer<void>();
      void checkReady() {
        if ((ready() || sourceGeneration != generation) &&
            !changed.isCompleted) {
          changed.complete();
        }
      }

      final trackSubscription = tracksStream.listen((_) => checkReady());
      final durationSubscription = durationStream.listen((_) => checkReady());
      final errorSubscription = errorStream.listen((_) {
        if (!changed.isCompleted) changed.complete();
      });
      try {
        checkReady();
        if (!changed.isCompleted) {
          try {
            await changed.future.timeout(const Duration(seconds: 10));
          } on TimeoutException {
            // Some playable files do not provide a duration. Return their
            // available stream facts after a bounded readiness wait.
          }
        }
      } finally {
        await trackSubscription.cancel();
        await durationSubscription.cancel();
        await errorSubscription.cancel();
      }
    }
    if (generation != sourceGeneration || loadedMediaUri != requested) {
      return null;
    }
    final tracks = _player.state.tracks;
    final duration = _player.state.duration;
    final videoParams = _player.state.videoParams;
    String? container;
    final platform = _player.platform;
    if (platform is NativePlayer) {
      try {
        container = await platform
            .getProperty('file-format')
            .timeout(const Duration(seconds: 3));
      } on Object {
        // Some mpv versions do not expose a container name.
      }
    }
    if (generation != sourceGeneration || loadedMediaUri != requested) {
      return null;
    }
    return MediaBackendSnapshot(
      tracks: tracks,
      duration: duration,
      videoParams: videoParams,
      selectedVideoId: _player.state.track.video.id,
      container: container,
    );
  }

  /// Emits selected track changes.
  Stream<Track> get selectedTracksStream => _player.stream.track;

  /// Opens and starts playing a media URI.
  Future<void> open(String uri) {
    _rejectUnsupportedLocalUri(uri);
    _directoryScan = null;
    _holdProgressForNewSource();
    final request = ++_requestGeneration;
    _sourceReady = false;
    return _openQueueSelection(Playlist([Media(uri)]), request);
  }

  void _rejectUnsupportedLocalUri(String uri) {
    final source = Uri.tryParse(uri);
    if (source == null) throw UnsupportedMediaException();
    if (source.scheme.isNotEmpty && source.scheme != 'file') return;
    final filePath = source.scheme == 'file' ? source.toFilePath() : uri;
    if (!MediaFormatPolicy.mayOpenExplicitly(filePath)) {
      LifecycleTrace.event(
        'media.open.failed',
        session: sessionId,
        detail: 'reason=unsupported-or-invalid',
      );
      throw UnsupportedMediaException();
    }
  }

  Future<void> _openPlayer(Playable media, String uri, int generation) async {
    // Finish an in-flight subtitle command before replacing its media source.
    await _subtitleTail;
    if (_closed || generation != _requestGeneration) return;
    // mpv retains sub-delay on this Player across media opens.
    await _writeSubtitleDelay(0);
    if (_closed || generation != _requestGeneration) return;
    Duration? resume;
    var lookupFailed = false;
    try {
      resume = await resumePositionForUri?.call(canonicalMediaUri(uri));
    } on Object catch (error) {
      lookupFailed = true;
      stderr.writeln('VPFL could not read resume position: $error');
    }
    if (_closed || generation != _requestGeneration) return;
    final name = Uri.tryParse(uri)?.pathSegments.lastOrNull ?? 'media';
    LifecycleTrace.event(
      'player.open.begin',
      session: sessionId,
      detail: 'file=${Uri.encodeComponent(name)}',
    );
    await _player.open(media);
    if (_closed || generation != _requestGeneration) return;
    if (resume != null) {
      final restored = await _restorePosition(resume, generation);
      if (_closed || generation != _requestGeneration) return;
      if (!restored) {
        stderr.writeln('VPFL could not verify resume for $uri');
      }
      _progressReady = restored;
    } else {
      _progressReady = !lookupFailed;
    }
    await _observeSubtitleDelay();
    LifecycleTrace.event('player.open.complete', session: sessionId);
  }

  Future<bool> _restorePosition(Duration target, int generation) async {
    try {
      if (duration <= Duration.zero) {
        await durationStream
            .firstWhere((value) => value > Duration.zero)
            .timeout(const Duration(seconds: 10));
      }
      if (_closed || generation != _requestGeneration) return false;
      final loadedDuration = duration;
      if (loadedDuration <= Duration.zero || target >= loadedDuration) {
        return false;
      }
      final earliest = target - const Duration(seconds: 1);
      final observed = Completer<bool>();
      final subscription = positionStream.listen(
        (value) {
          if (!observed.isCompleted &&
              value >= earliest &&
              value < loadedDuration) {
            observed.complete(true);
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!observed.isCompleted) observed.complete(false);
        },
      );
      try {
        await _player.seek(target);
        if (_closed || generation != _requestGeneration) return false;
        if (position >= earliest && position < loadedDuration) return true;
        final restored = await observed.future.timeout(
          const Duration(seconds: 5),
        );
        return restored && !_closed && generation == _requestGeneration;
      } finally {
        await subscription.cancel();
      }
    } on Object catch (error) {
      stderr.writeln('VPFL resume seek failed: $error');
      return false;
    }
  }

  NativePlayer get _nativePlayer {
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      throw StateError('Native subtitle settings are unavailable.');
    }
    return platform;
  }

  void _publishSubtitleDelay(int milliseconds) {
    if (_subtitleDelayMilliseconds == milliseconds) return;
    _subtitleDelayMilliseconds = milliseconds;
    if (!_subtitleDelayController.isClosed) {
      _subtitleDelayController.add(milliseconds);
    }
  }

  Future<void> _observeSubtitleDelay() async {
    if (_observingSubtitleDelay) return;
    await _nativePlayer.observeProperty('sub-delay', (value) async {
      try {
        _publishSubtitleDelay(subtitleDelayMillisecondsFromNative(value));
      } on FormatException catch (error) {
        stderr.writeln('VPFL could not read subtitle delay: $error');
      }
    });
    _observingSubtitleDelay = true;
    _publishSubtitleDelay(
      subtitleDelayMillisecondsFromNative(
        await _nativePlayer.getProperty('sub-delay'),
      ),
    );
  }

  Future<void> _writeSubtitleDelay(int milliseconds) async {
    await _nativePlayer.setProperty(
      'sub-delay',
      subtitleDelayNativeValue(milliseconds),
    );
    final applied = subtitleDelayMillisecondsFromNative(
      await _nativePlayer.getProperty('sub-delay'),
    );
    if (applied != milliseconds) {
      throw StateError('Native subtitle delay did not change.');
    }
    _publishSubtitleDelay(applied);
  }

  /// Changes subtitle timing in 100 ms steps, bounded by the UI's ±5 s range.
  Future<void> adjustSubtitleDelay(int stepMilliseconds) {
    if (stepMilliseconds != -100 && stepMilliseconds != 100) {
      throw ArgumentError.value(stepMilliseconds, 'stepMilliseconds');
    }
    return _queueSubtitleOperation((_) async {
      final current = subtitleDelayMillisecondsFromNative(
        await _nativePlayer.getProperty('sub-delay'),
      );
      if ((stepMilliseconds > 0 && current >= 5000) ||
          (stepMilliseconds < 0 && current <= -5000)) {
        return;
      }
      final next = current >= -5000 && current <= 5000
          ? (current + stepMilliseconds).clamp(-5000, 5000).toInt()
          : current + stepMilliseconds;
      if (next != current) await _writeSubtitleDelay(next);
    });
  }

  Future<void> resetSubtitleDelay() =>
      _queueSubtitleOperation((_) => _writeSubtitleDelay(0));

  /// Native readback for Linux integration checks and diagnostics.
  Future<int> nativeSubtitleDelayMilliseconds() async =>
      subtitleDelayMillisecondsFromNative(
        await _nativePlayer.getProperty('sub-delay'),
      );

  /// Native subtitle cue visible at the current playback position.
  Future<String> nativeSubtitleText() => _nativePlayer.getProperty('sub-text');

  Future<double> nativeTimePositionSeconds() async =>
      double.parse(await _nativePlayer.getProperty('time-pos'));

  Future<void> _openQueueSelection(
    Playlist queue,
    int generation, {
    bool preparingDirectory = false,
  }) {
    return _enqueueOpen(() async {
      if (_closed || generation != _requestGeneration) return;
      _setQueue(queue, preparingDirectory: preparingDirectory);
      final media = queue.medias[queue.index];
      _sourceOpenController.add(generation);
      await _openPlayer(media, media.uri, generation);
      if (!_closed && generation == _requestGeneration) _sourceReady = true;
    });
  }

  void _setQueue(Playlist queue, {bool preparingDirectory = false}) {
    _directoryQueue = queue;
    _progression.reset(
      queue.medias.length,
      queue.index,
      keepShuffleForSingle: preparingDirectory,
    );
    _playlistController.add(queue);
    _shuffleController.add(_progression.shuffle);
  }

  Future<void> _onCompleted() async {
    final generation = _requestGeneration;
    if (_closed ||
        !_sourceReady ||
        _handledCompletionGeneration == generation) {
      return;
    }
    // A short video may end while the directory queue is still being built.
    final scan = _directoryScan;
    if (scan != null && scan.generation == generation) await scan.done;
    // A damaged file can signal EOF after yielding a few frames. Only
    // advance when playback reached the source's advertised duration.
    await Future<void>.delayed(Duration.zero);
    if (_closed ||
        !_sourceReady ||
        generation != _requestGeneration ||
        _handledCompletionGeneration == generation ||
        !_player.state.completed ||
        duration <= Duration.zero ||
        position + const Duration(milliseconds: 250) < duration) {
      return;
    }
    _handledCompletionGeneration = generation;
    if (_progression.repeat == PlaylistMode.none && !_progression.canNext) {
      return;
    }
    final transition = _navigate(_progression.complete);
    final transitionGeneration = _requestGeneration;
    try {
      await transition;
    } on Object catch (error, stackTrace) {
      stderr.writeln('VPFL automatic queue open failed: $error\n$stackTrace');
      if (_closed || transitionGeneration != _requestGeneration) return;
      if (!_errorController.isClosed) _errorController.add(error.toString());
    }
  }

  Future<void> _enqueueOpen(Future<void> Function() operation) => _closed
      ? Future<void>.error(StateError('Player is closed'))
      : _openCoordinator.run(operation);

  void _clearDirectoryQueue() {
    if (_directoryQueue == null) return;
    _directoryQueue = null;
    _sourceReady = false;
    _progression.clear();
    _shuffleController.add(false);
    if (!_playlistController.isClosed) {
      _playlistController.add(_player.state.playlist);
    }
  }

  /// Opens nearby video files as a queue so edge controls can navigate them.
  /// A file picker grant may only cover one file; in that case open it alone.
  Future<void> openWithDirectory(String uri) async {
    if (_closed) throw StateError('Player is closed');
    _rejectUnsupportedLocalUri(uri);
    final source = Uri.tryParse(uri);
    if (source == null || source.scheme != 'file') {
      return open(uri);
    }
    _directoryScan = null;
    _holdProgressForNewSource();
    final request = ++_requestGeneration;
    _sourceReady = false;
    final selected = source.toFilePath();
    FileSystemEntityType selectedType;
    try {
      selectedType = (await File(selected).stat()).type;
    } on FileSystemException {
      selectedType = FileSystemEntityType.notFound;
    }
    if (selectedType != FileSystemEntityType.file) {
      LifecycleTrace.event(
        'media.open.failed',
        session: sessionId,
        detail: 'reason=unsupported-or-invalid',
      );
      throw UnsupportedMediaException();
    }
    if (_closed || request != _requestGeneration) return;
    final item = Media(uri);
    final opening = _openQueueSelection(
      Playlist([item]),
      request,
      preparingDirectory: true,
    );
    final pending = opening.then(
      (_) => _loadDirectoryQueue(selected, item, request),
      onError: (Object _, StackTrace _) =>
          _loadDirectoryQueue(selected, item, request),
    );
    _directoryScan = (generation: request, done: pending);
    unawaited(
      pending.whenComplete(() {
        if (_directoryScan?.generation == request) _directoryScan = null;
      }),
    );
    await opening;
  }

  Future<void> _loadDirectoryQueue(
    String selected,
    Media item,
    int request,
  ) async {
    // Stopping a failed source preserves its navigation queue. Only another
    // selection, leaving the player, or disposal cancels this discovery.
    bool isCurrent() => !_closed && _directoryScan?.generation == request;
    if (!isCurrent()) return;
    final siblings = <String>[];
    try {
      final directory = Directory(path.dirname(selected));
      final entries =
          listDirectory?.call(directory) ?? directory.list(followLinks: false);
      await for (final entity in entries) {
        if (!isCurrent()) return;
        if (siblings.length >= 2000) break;
        if (entity is File &&
            entity.path != selected &&
            MediaFormatPolicy.mayScan(entity.path) &&
            await MediaFormatPolicy.hasTransportStreamSignature(entity)) {
          siblings.add(entity.path);
        }
      }
    } on Object catch (error) {
      // A file-picker grant may only cover the chosen file.
      stderr.writeln('VPFL could not list adjacent media: $error');
      siblings.clear();
    }
    if (!isCurrent()) return;
    if (siblings.isEmpty) {
      if (_progression.shuffle) await setShuffle(false);
      return;
    }
    siblings.add(selected);
    siblings.sort(
      (a, b) => path
          .basename(a)
          .toLowerCase()
          .compareTo(path.basename(b).toLowerCase()),
    );
    // Publish the expanded navigation queue without reopening the active media.
    _setQueue(
      Playlist([
        for (final file in siblings)
          file == selected ? item : Media(Uri.file(file).toString()),
      ], index: siblings.indexOf(selected)),
    );
  }

  /// Opens a queue and starts at [startIndex].
  Future<void> openQueue(List<String> uris, {int startIndex = 0}) {
    if (uris.isEmpty) {
      throw ArgumentError.value(uris, 'uris', 'Queue cannot be empty.');
    }
    RangeError.checkValidIndex(startIndex, uris, 'startIndex');
    for (final uri in uris) {
      _rejectUnsupportedLocalUri(uri);
    }
    _directoryScan = null;
    final Playlist queue = Playlist(
      uris.map(Media.new).toList(growable: false),
      index: startIndex,
    );
    _holdProgressForNewSource();
    final request = ++_requestGeneration;
    _sourceReady = false;
    return _openQueueSelection(queue, request);
  }

  /// Toggles playback.
  Future<void> playOrPause() async {
    LifecycleTrace.event(
      isPlaying ? 'player.pause' : 'player.play',
      session: sessionId,
    );
    await _player.playOrPause();
  }

  /// Seeks to [position].
  Future<void> seek(Duration position) => _player.seek(position);

  /// Seeks relative to the current position, clamped to the media duration.
  Future<void> seekBy(Duration offset) => NativePlayer.lock.synchronized(
    () async {
      // The backend accumulates relative seeks while a previous seek is still
      // pending. The position stream can lag behind those requests.
      if (duration <= Duration.zero || _player.state.completed) {
        final target = position + offset;
        final clamped = Duration(
          milliseconds: target.inMilliseconds.clamp(0, duration.inMilliseconds),
        );
        await _nativePlayer.seek(clamped, synchronized: false);
        return;
      }
      await _nativePlayer.command([
        'seek',
        (offset.inMilliseconds / 1000).toStringAsFixed(3),
        'relative+exact',
      ]);
    },
  );

  /// Moves to the next item when the queue contains multiple items.
  Future<void> next() async {
    if (_closed || !_progression.canNext) return;
    await _navigate(_progression.next);
  }

  /// Moves to the previous item when the queue contains multiple items.
  Future<void> previous() async {
    if (_closed || !_progression.canPrevious) return;
    await _navigate(_progression.previous);
  }

  Future<void> _navigate(int? Function() select) {
    _directoryScan = null;
    _holdProgressForNewSource();
    final request = ++_requestGeneration;
    _sourceReady = false;
    return _enqueueOpen(() async {
      if (_closed || request != _requestGeneration) return;
      final queue = _directoryQueue;
      if (queue == null) return;
      final index = select();
      if (index == null) return;
      final media = queue.medias[index];
      _directoryQueue = Playlist(queue.medias, index: index);
      _playlistController.add(_directoryQueue!);
      _sourceOpenController.add(request);
      await _openPlayer(media, media.uri, request);
      if (!_closed && request == _requestGeneration) _sourceReady = true;
    });
  }

  /// Sets volume, clamped to media_kit's 0–100 range.
  Future<void> setVolume(double value) =>
      _player.setVolume(value.clamp(0, 100));

  /// Adjusts volume against the backend's current value, clamped to 0–100.
  Future<void> adjustVolume(double offset) =>
      NativePlayer.lock.synchronized(() async {
        final current = double.parse(await _nativePlayer.getProperty('volume'));
        await _nativePlayer.command([
          'set',
          'volume',
          (current + offset).clamp(0, 100).toString(),
        ]);
      });

  /// Toggles between muted and full volume.
  Future<void> toggleMute() => NativePlayer.lock.synchronized(
    // Resolve each toggle against mpv's current volume, not the delayed stream
    // snapshot. Share media_kit's command lock with absolute volume changes.
    () => _nativePlayer.command(['cycle-values', 'volume', '0', '100']),
  );

  /// Sets playback speed.
  Future<void> setRate(double value) {
    if (!value.isFinite || value <= 0) {
      throw ArgumentError.value(
        value,
        'value',
        'Playback rate must be positive.',
      );
    }
    return _player.setRate(value);
  }

  /// Toggles shuffle; a one-item queue always remains unshuffled.
  Future<void> setShuffle(bool value) async {
    _progression.setShuffle(value);
    _shuffleController.add(_progression.shuffle);
    if (_directoryQueue case final queue?) _playlistController.add(queue);
  }

  /// Sets repeat behavior for the current queue.
  Future<void> setPlaylistMode(PlaylistMode mode) async {
    _progression.repeat = mode;
    _playlistModeController.add(mode);
    if (_directoryQueue case final queue?) _playlistController.add(queue);
  }

  /// Captures the current frame using the playback engine.
  Future<Uint8List?> screenshot({bool includeSubtitles = true}) =>
      _player.screenshot(
        format: 'image/png',
        includeLibassSubtitles: includeSubtitles,
      );

  Future<void> _queueSubtitleOperation(
    Future<void> Function(int generation) operation,
  ) {
    final generation = _requestGeneration;
    final result = _subtitleTail.then((_) async {
      if (_closed) throw StateError('Player is closed.');
      if (generation != _requestGeneration) return;
      if (!_sourceReady) throw StateError('No media source is ready.');
      await operation(generation);
    });
    _subtitleTail = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return result;
  }

  Future<String> _nativeSubtitleId() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      throw StateError('Native subtitle state is unavailable.');
    }
    return platform.getProperty('sid');
  }

  /// Effective mpv subtitle selection, queried only for diagnostics.
  Future<String> effectiveSubtitleId() => _nativeSubtitleId();

  /// Number of native subtitle streams in the current media.
  Future<int> nativeSubtitleTrackCount() async =>
      (await _nativeSubtitleTracks()).length;

  Future<List<Map<String, dynamic>>> _nativeSubtitleTracks() async {
    final platform = _player.platform;
    if (platform is! NativePlayer) {
      throw StateError('Native subtitle tracks are unavailable.');
    }
    final decoded = jsonDecode(await platform.getProperty('track-list'));
    if (decoded is! List) {
      throw StateError('Native subtitle track list is unavailable.');
    }
    return decoded
        .whereType<Map<String, dynamic>>()
        .where((entry) => entry['type'] == 'sub')
        .toList(growable: false);
  }

  Future<SubtitleTrack?> _externalTrackForPath(String canonicalPath) async {
    for (final native in await _nativeSubtitleTracks()) {
      if (native['external'] != true ||
          native['external-filename'] is! String) {
        continue;
      }
      final nativePath = await canonicalSubtitlePath(
        native['external-filename'] as String,
      );
      if (nativePath != canonicalPath) continue;
      final id = '${native['id']}';
      return _waitForMediaKitSubtitle(id);
    }
    return null;
  }

  Future<SubtitleTrack> _waitForMediaKitSubtitle(String id) async {
    SubtitleTrack? current() {
      for (final track in _player.state.tracks.subtitle) {
        if (track.id == id) return track;
      }
      return null;
    }

    final available = current();
    if (available != null) return available;
    final changed = Completer<SubtitleTrack>();
    final subscription = _player.stream.tracks.listen((tracks) {
      for (final track in tracks.subtitle) {
        if (track.id == id && !changed.isCompleted) changed.complete(track);
      }
    });
    try {
      final nowAvailable = current();
      if (nowAvailable != null) return nowAvailable;
      return await changed.future.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      throw StateError(
        'Native subtitle track $id was not reported by media_kit.',
      );
    } finally {
      await subscription.cancel();
    }
  }

  Future<void> _selectSubtitle(SubtitleTrack track) async {
    await _player.setSubtitleTrack(track);
    if (track.id == 'auto' || track.uri || track.data) return;
    final sid = await _nativeSubtitleId();
    if (sid != track.id) {
      throw StateError(
        'Native subtitle selection did not change to ${track.id}.',
      );
    }
  }

  /// Selects a video, audio, or subtitle track.
  Future<void> setTrack(Object track) => switch (track) {
    VideoTrack value => _player.setVideoTrack(value),
    AudioTrack value => _player.setAudioTrack(value),
    SubtitleTrack value => _queueSubtitleOperation((_) async {
      if (value.uri || value.data) {
        throw ArgumentError('Use loadSubtitleFile for external subtitles.');
      }
      final previous = _player.state.track.subtitle;
      try {
        await _selectSubtitle(value);
      } on Object catch (error, stackTrace) {
        try {
          await _selectSubtitle(previous);
        } on Object catch (restoreError) {
          stderr.writeln(
            'VPFL could not restore subtitle selection: $restoreError',
          );
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
    }),
    _ => Future<void>.error(ArgumentError.value(track, 'track')),
  };

  /// Adds and selects a local SRT, ASS, SSA, or WebVTT subtitle track.
  Future<void> loadSubtitleFile(String filePath) => _queueSubtitleOperation(
    (generation) => _loadSubtitleFile(filePath, generation),
  );

  Future<void> _loadSubtitleFile(String filePath, int generation) async {
    final canonicalPath = await canonicalSubtitlePath(filePath);
    if (canonicalPath == null) {
      throw ArgumentError.value(filePath, 'filePath', 'Expected a local file');
    }
    if (!await File(canonicalPath).exists()) {
      throw FileSystemException('Subtitle file does not exist', filePath);
    }
    final extension = path
        .extension(canonicalPath)
        .replaceFirst('.', '')
        .toLowerCase();
    if (!MediaFormatPolicy.supportedSubtitleExtensions.contains(extension)) {
      throw ArgumentError.value(
        filePath,
        'filePath',
        'Unsupported subtitle format',
      );
    }
    if (generation != _requestGeneration || _closed) return;
    final existing = await _externalTrackForPath(canonicalPath);
    if (existing != null) {
      await _selectSubtitle(existing);
      return;
    }

    final previous = _player.state.track.subtitle;
    final beforeCount = (await _nativeSubtitleTracks()).length;
    final changed = Completer<void>();
    final subscription = _player.stream.tracks.listen((tracks) {
      final count = tracks.subtitle
          .where((track) => track.id != 'auto' && track.id != 'no')
          .length;
      if (count > beforeCount && !changed.isCompleted) changed.complete();
    });
    try {
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(
          Uri.file(canonicalPath).toString(),
          title: path.basename(canonicalPath),
        ),
      );
      if (generation != _requestGeneration || _closed) return;
      var loaded = await _externalTrackForPath(canonicalPath);
      if (loaded == null) {
        try {
          await changed.future.timeout(const Duration(seconds: 2));
        } on TimeoutException {
          // A rejected native command need not emit a track-list update.
        }
        if (generation != _requestGeneration || _closed) return;
        loaded = await _externalTrackForPath(canonicalPath);
      }
      if (loaded == null) {
        throw const SubtitleLoadException();
      }
      await _selectSubtitle(loaded);
    } on Object catch (error, stackTrace) {
      if (generation == _requestGeneration && !_closed) {
        // media_kit may have recorded the requested URI even when mpv rejected
        // it. Restore the last usable request without re-adding its file.
        try {
          final restore = previous.uri
              ? await _externalTrackForPath(
                  (await canonicalSubtitlePath(previous.id)) ?? '',
                )
              : previous;
          await _selectSubtitle(restore ?? SubtitleTrack.auto());
        } on Object catch (restoreError) {
          stderr.writeln(
            'VPFL could not restore subtitle selection: $restoreError',
          );
        }
      }
      Error.throwWithStackTrace(error, stackTrace);
    } finally {
      await subscription.cancel();
    }
  }

  /// Stops the foreground session while retaining the one player for reuse.
  Future<void> stop() async {
    if (_closed) return;
    _directoryScan = null;
    _holdProgressForNewSource();
    ++_requestGeneration;
    _sourceReady = false;
    _clearDirectoryQueue();
    LifecycleTrace.event('player.stop.begin', session: sessionId);
    final request = _requestGeneration;
    await _openCoordinator.cancelPending();
    await _subtitleTail;
    if (request == _requestGeneration && !_closed) {
      await _player.stop();
      await _writeSubtitleDelay(0);
    }
    LifecycleTrace.event('player.stop.complete', session: sessionId);
  }

  /// Stops a failed source without discarding its directory navigation queue.
  Future<void> stopFailedMedia() {
    _holdProgressForNewSource();
    final request = ++_requestGeneration;
    _sourceReady = false;
    return _enqueueOpen(() async {
      await _subtitleTail;
      if (request == _requestGeneration && !_closed) {
        await _player.stop();
        await _writeSubtitleDelay(0);
      }
    });
  }

  /// Releases the player; media_kit releases VideoController via its callback.
  Future<void> dispose() => _disposeFuture ??= _dispose();

  Future<void> _dispose() async {
    LifecycleTrace.event('player.dispose.begin', session: sessionId);
    _closed = true;
    _directoryScan = null;
    _holdProgressForNewSource();
    ++_requestGeneration;
    _sourceReady = false;
    await _openCoordinator.close();
    await _subtitleTail;
    if (_observingSubtitleDelay) {
      await _nativePlayer.unobserveProperty('sub-delay');
      _observingSubtitleDelay = false;
    }
    if (_videoControllerCreated) {
      LifecycleTrace.event(
        'video_controller.dispose.begin',
        session: sessionId,
      );
    }
    await _player.dispose();
    await _nativeErrorSubscription.cancel();
    await _nativePlaylistSubscription.cancel();
    await _completionSubscription.cancel();
    await _playlistController.close();
    await _shuffleController.close();
    await _playlistModeController.close();
    await _errorController.close();
    await _subtitleDelayController.close();
    await _sourceOpenController.close();
    if (_videoControllerCreated) {
      LifecycleTrace.event(
        'video_controller.dispose.complete',
        session: sessionId,
      );
    }
    LifecycleTrace.event('player.dispose.complete', session: sessionId);
  }
}

/// A subtitle file that mpv did not add to the current native track list.
class SubtitleLoadException implements Exception {
  const SubtitleLoadException();

  @override
  String toString() =>
      'Could not load this subtitle file. It may be invalid or unsupported.';
}

class UnsupportedMediaException implements Exception {
  @override
  String toString() => 'VPFL could not open this file.';
}
