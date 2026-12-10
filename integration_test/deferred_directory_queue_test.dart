import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:drift/native.dart';
import 'package:media_kit/media_kit.dart';
import 'package:vpfl/data/model/app_database.dart';
import 'package:vpfl/data/playback_service_provider.dart';
import 'package:vpfl/data/playback_history_recorder_provider.dart';
import 'package:vpfl/data/persistence_providers.dart';
import 'package:vpfl/data/services/playback_service.dart';
import 'package:vpfl/ui/app.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  const source = String.fromEnvironment('VPFL_TEST_VIDEO');

  testWidgets('a video renders before its directory queue is ready', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('vpfl-lazy-queue-');
    final first = await File(source).copy('${directory.path}/a-neighbour.mp4');
    final selected = await File(source)
        .copy('${directory.path}/b-selected.mp4');
    final last = await File(source).copy('${directory.path}/c-neighbour.mp4');
    final entries = StreamController<FileSystemEntity>();
    final playback = PlaybackService(listDirectory: (_) => entries.stream);
    final database = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        playbackServiceProvider.overrideWithValue(playback),
      ],
    );
    try {
      await playback.useNullAudioOutput();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: VpflApp(
            initialMediaUri: selected.uri.toString(),
            startupError: null,
          ),
        ),
      );
      final renderer = await playback.videoController.platform.future;
      for (var i = 0; i < 80 && (renderer.rect.value?.width ?? 0) <= 1; i++) {
        await tester.pump(const Duration(milliseconds: 250));
      }
      await renderer.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 20),
      );
      expect(playback.playlist.medias, hasLength(1));
      expect(playback.playlist.medias.single.uri, selected.path);
      final history = container.read(playbackHistoryRepositoryProvider);
      final uri = selected.uri.toString();
      await history
          .watchRecent()
          .firstWhere((rows) => rows.any((row) => row.uri == uri))
          .timeout(const Duration(seconds: 10));
      final sourceGeneration = playback.sourceGeneration;
      final queueReady = playback.playlistStream
          .firstWhere((queue) => queue.medias.length == 3)
          .timeout(const Duration(seconds: 10));
      entries.add(last);
      entries.add(first);
      await entries.close();
      final queue = await queueReady;
      expect(queue.medias.map((media) => media.uri), [
        first.path,
        selected.path,
        last.path,
      ]);
      expect(queue.index, 1);
      expect(playback.sourceGeneration, sourceGeneration);
      expect(playback.canPrevious && playback.canNext, isTrue);
      final seeked = playback.positionStream
          .firstWhere((position) => position >= const Duration(seconds: 11))
          .timeout(const Duration(seconds: 10));
      await playback.seek(const Duration(seconds: 12));
      await seeked;
      await container.read(playbackHistoryRecorderProvider).dispose();
      expect(await history.resumePosition(uri), isNotNull);
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      if (!entries.isClosed) {
        final closed = entries.close();
        if (entries.hasListener) await closed;
      }
      await container.read(playbackHistoryRecorderProvider).dispose();
      await playback.dispose();
      await database.close();
      container.dispose();
      await directory.delete(recursive: true);
    }
  }, skip: source.isEmpty);
}
