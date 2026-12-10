import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vpfl/data/model/app_database.dart';
import 'package:vpfl/data/persistence_providers.dart';
import 'package:vpfl/data/playback_history_recorder_provider.dart';
import 'package:vpfl/data/playback_service_provider.dart';
import 'package:vpfl/data/repositories/playback_history_repository.dart';
import 'package:vpfl/data/services/playback_history_recorder.dart';
import 'package:vpfl/data/services/playback_service.dart';
import 'package:vpfl/data/thumbnail_providers.dart';
import 'package:vpfl/ui/app.dart';
import 'package:vpfl/ui/core/widgets/window_controls.dart';

void main() {
  for (final played in [false, true]) {
    testWidgets(
      played
          ? 'Home shutdown still flushes and disposes an existing player'
          : 'Home-only shutdown never creates playback resources',
      (tester) async {
        final events = <String>[];
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(_Database(events)),
            settingsRepositoryProvider.overrideWithValue(_Settings()),
            savedFoldersProvider.overrideWith((ref) => Stream.value(const [])),
            recentPlaybackProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            homeLibraryMediaProvider.overrideWith(
              (ref) => Stream.value(const []),
            ),
            playbackServiceProvider.overrideWith((ref) {
              events.add('create player');
              return _Playback(events);
            }),
            playbackHistoryRecorderProvider.overrideWith((ref) {
              events.add('create recorder');
              return _Recorder(events);
            }),
            thumbnailServiceProvider.overrideWith((ref) {
              throw StateError('Closing empty Home must not start thumbnails');
            }),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const VpflApp(initialMediaUri: null, startupError: null),
          ),
        );
        await tester.pumpAndSettle();

        // Simulate returning to Home after those services were already used.
        if (played) {
          container.read(playbackServiceProvider);
          container.read(playbackHistoryRecorderProvider);
        }
        final closing = WindowCommands.shutdownHandler!();
        await tester.pumpAndSettle();
        await closing;
        expect(
          events,
          played
              ? [
                  'create player',
                  'create recorder',
                  'stop',
                  'flush recorder',
                  'dispose player',
                  'close database',
                ]
              : ['close database'],
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}

class _Playback implements PlaybackService {
  _Playback(this.events);

  final List<String> events;

  @override
  Future<void> stop() async => events.add('stop');

  @override
  Future<void> dispose() async => events.add('dispose player');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Recorder implements PlaybackHistoryRecorder {
  _Recorder(this.events);

  final List<String> events;

  @override
  Future<void> dispose() async => events.add('flush recorder');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Database implements AppDatabase {
  _Database(this.events);

  final List<String> events;

  @override
  Future<void> close() async => events.add('close database');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Settings implements SettingsRepository {
  @override
  Future<String?> getValue(String key) async => null;

  @override
  Future<bool> getBool(String key, {required bool defaultValue}) async =>
      defaultValue;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
