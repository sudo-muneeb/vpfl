import '../model/app_database.dart';
import 'lifecycle_trace.dart';
import 'playback_history_recorder.dart';
import 'playback_service.dart';
import 'thumbnail_service.dart';

/// One awaited, idempotent shutdown path for the app-owned resources.
class ApplicationShutdown {
  ApplicationShutdown({
    required this.playback,
    required this.history,
    required this.thumbnails,
    required this.database,
  });

  final PlaybackService? playback;
  final PlaybackHistoryRecorder? history;
  final ThumbnailService? thumbnails;
  final AppDatabase database;
  Future<void>? _shutdownFuture;

  Future<void> shutdown() => _shutdownFuture ??= _shutdown();

  Future<void> _shutdown() async {
    if (playback case final player?) {
      LifecycleTrace.event('app.shutdown.stop');
      await player.stop();
    }
    if (history case final recorder?) {
      LifecycleTrace.event('app.shutdown.history');
      await recorder.dispose();
    }
    if (playback case final player?) {
      LifecycleTrace.event('app.shutdown.player');
      // media_kit owns the VideoController release callback and native texture.
      await player.dispose();
    }
    if (thumbnails case final service?) {
      LifecycleTrace.event('app.shutdown.thumbnails');
      await service.close();
    }
    LifecycleTrace.event('app.shutdown.database');
    await database.close();
    LifecycleTrace.event('app.shutdown.complete');
  }
}
