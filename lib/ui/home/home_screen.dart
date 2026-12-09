import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;

import '../../data/persistence_providers.dart';
import '../../data/model/app_database.dart';
import '../library/media_card.dart';

/// Home surface for recent media and the indexed video library.
class HomeScreen extends ConsumerWidget {
  const HomeScreen({
    required this.onOpenMedia,
    required this.onShowAllVideos,
    this.onShowDetails,
    this.onShowContainingFolder,
    super.key,
  });
  final ValueChanged<String> onOpenMedia;
  final VoidCallback onShowAllVideos;
  final ValueChanged<String>? onShowDetails;
  final ValueChanged<String>? onShowContainingFolder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recent = ref.watch(recentPlaybackProvider);
    final library = ref.watch(homeLibraryMediaProvider);
    return LayoutBuilder(
      builder: (context, constraints) {
        final horizontalPadding = constraints.maxWidth < 700 ? 24.0 : 36.0;
        return ListView(
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            34,
            horizontalPadding,
            40,
          ),
          children: [
            Text('Home', style: Theme.of(context).textTheme.headlineMedium),
            const SizedBox(height: 8),
            Text(
              'Your local videos, ready when you are.',
              style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 40),
            _SectionHeading(
              title: 'Recent videos',
              subtitle: 'Pick up where you left off.',
            ),
            const SizedBox(height: 16),
            recent.when(
              data: (List<PlaybackHistory> entries) => entries.isEmpty
                  ? const _EmptyLibraryCard(
                      icon: Icons.history,
                      title: 'Nothing played yet',
                      message: 'Videos you play will appear here.',
                    )
                  : _HomeCardGrid(
                      cards: [
                        for (final entry in entries.take(8))
                          _RecentMediaCard(
                            entry: entry,
                            onTap: () => onOpenMedia(entry.uri),
                            onShowDetails: onShowDetails,
                            onShowContainingFolder: onShowContainingFolder,
                          ),
                      ],
                    ),
              loading: () => const LinearProgressIndicator(),
              error: (Object error, StackTrace stack) => _EmptyLibraryCard(
                icon: Icons.error_outline,
                title: 'History is unavailable',
                message: error.toString(),
              ),
            ),
            const SizedBox(height: 42),
            _SectionHeading(
              title: 'From your library',
              action: TextButton(
                onPressed: onShowAllVideos,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('View all videos'),
                    SizedBox(width: 8),
                    Icon(Icons.arrow_forward, size: 18),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            library.when(
              data: (items) => items.isEmpty
                  ? const _EmptyLibraryCard(
                      icon: Icons.video_library_outlined,
                      title: 'Your library is empty',
                      message: 'Add a folder to start building your library.',
                    )
                  : _HomeCardGrid(
                      cards: [
                        for (final item in items.take(10))
                          MediaCard(
                            title: path.basename(item.path),
                            filePath: item.path,
                            onTap: () => onOpenMedia(item.uri),
                            onShowDetails: onShowDetails == null
                                ? null
                                : () => onShowDetails!(item.path),
                            onShowContainingFolder:
                                onShowContainingFolder == null
                                ? null
                                : () => onShowContainingFolder!(item.path),
                          ),
                      ],
                    ),
              loading: () => const LinearProgressIndicator(),
              error: (Object error, StackTrace stack) => _EmptyLibraryCard(
                icon: Icons.error_outline,
                title: 'Library is unavailable',
                message: error.toString(),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _RecentMediaCard extends StatelessWidget {
  const _RecentMediaCard({
    required this.entry,
    required this.onTap,
    required this.onShowDetails,
    required this.onShowContainingFolder,
  });

  final PlaybackHistory entry;
  final VoidCallback onTap;
  final ValueChanged<String>? onShowDetails;
  final ValueChanged<String>? onShowContainingFolder;

  @override
  Widget build(BuildContext context) {
    final hasDuration = entry.durationMs > 0;
    final localPath = _localPath(entry.uri);
    return MediaCard(
      title: localPath == null ? entry.displayName : path.basename(localPath),
      watchedTime: hasDuration && !entry.completed
          ? '${_time(entry.positionMs)} / ${_time(entry.durationMs)}'
          : null,
      progress: entry.completed
          ? 1
          : hasDuration
          ? entry.positionMs / entry.durationMs
          : null,
      filePath: localPath,
      onTap: onTap,
      onShowDetails: localPath == null || onShowDetails == null
          ? null
          : () => onShowDetails!(localPath),
      onShowContainingFolder:
          localPath == null || onShowContainingFolder == null
          ? null
          : () => onShowContainingFolder!(localPath),
    );
  }

  static String? _localPath(String uri) {
    final Uri? parsed = Uri.tryParse(uri);
    return parsed?.scheme == 'file' ? parsed!.toFilePath() : null;
  }

  String _time(int milliseconds) {
    final duration = Duration(milliseconds: milliseconds);
    final minutes = (duration.inMinutes % 60).toString().padLeft(2, '0');
    final seconds = (duration.inSeconds % 60).toString().padLeft(2, '0');
    return duration.inHours > 0
        ? '${duration.inHours}:$minutes:$seconds'
        : '$minutes:$seconds';
  }
}

class _HomeCardGrid extends StatelessWidget {
  const _HomeCardGrid({required this.cards});

  final List<Widget> cards;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 16.0;
      final columns = ((constraints.maxWidth + gap) / 260).floor().clamp(1, 5);
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: 16,
        children: [
          for (final card in cards) SizedBox(width: width, child: card),
        ],
      );
    },
  );
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.title, this.subtitle, this.action});

  final String title;
  final String? subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(title, style: Theme.of(context).textTheme.titleLarge),
            ),
            ?action,
          ],
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 5),
          Text(
            subtitle!,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

class _EmptyLibraryCard extends StatelessWidget {
  const _EmptyLibraryCard({
    required this.icon,
    required this.title,
    required this.message,
  });

  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Row(
          children: [
            Icon(
              icon,
              size: 32,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
