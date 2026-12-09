import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:drift/native.dart';
import 'package:vpfl/data/model/app_database.dart';
import 'package:vpfl/data/persistence_providers.dart';
import 'package:vpfl/data/playback_service_provider.dart';
import 'package:vpfl/data/services/playback_service.dart';
import 'package:vpfl/data/services/library_scanner.dart';
import 'package:vpfl/data/repositories/playback_history_repository.dart';
import 'package:vpfl/ui/app.dart';
import 'package:vpfl/ui/core/themes/vpfl_theme.dart';
import 'package:vpfl/ui/core/themes/vpfl_theme_extension.dart';
import 'package:vpfl/ui/home/home_screen.dart';
import 'package:vpfl/ui/library/video_details_panel.dart';
import 'package:vpfl/ui/shell/app_destination.dart';
import 'package:vpfl/ui/shell/app_shell.dart';

void main() {
  testWidgets('saved folders refresh only after cached Home is shown', (
    tester,
  ) async {
    final media = StreamController<List<LibraryMediaItem>>();
    addTearDown(media.close);
    final scanner = _RecordingScanner();
    final folder = SavedFolder(
      id: 1,
      path: '/videos',
      displayName: 'Videos',
      addedAt: DateTime(2026),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          savedFoldersProvider.overrideWith((ref) => Stream.value([folder])),
          recentPlaybackProvider.overrideWith((ref) => Stream.value([])),
          homeLibraryMediaProvider.overrideWith((ref) => media.stream),
          libraryScannerProvider.overrideWithValue(scanner),
        ],
        child: MaterialApp(
          theme: VpflTheme.light,
          home: AppShell(
            themeMode: ThemeMode.light,
            onThemeModeChanged: (_) {},
            historyEnabled: true,
            resumeEnabled: true,
            onHistoryEnabledChanged: (_) {},
            onResumeEnabledChanged: (_) {},
            onOpenMedia: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(scanner.scans, isEmpty);

    media.add([]);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(scanner.scans, [folder.id]);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('library destination can be restored after player navigation', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    var destination = AppDestination.home;
    Widget shell() => ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        recentPlaybackProvider.overrideWith((ref) => Stream.value(const [])),
      ],
      child: MaterialApp(
        theme: VpflTheme.light,
        home: AppShell(
          initialDestination: destination,
          onLocationChanged: (selected, _) => destination = selected,
          themeMode: ThemeMode.light,
          onThemeModeChanged: (_) {},
          historyEnabled: true,
          resumeEnabled: true,
          onHistoryEnabledChanged: (_) {},
          onResumeEnabledChanged: (_) {},
          onOpenMedia: (_) {},
        ),
      ),
    );

    await tester.pumpWidget(shell());
    await tester.scrollUntilVisible(
      find.text('View all videos'),
      250,
      scrollable: find.descendant(
        of: find.byType(HomeScreen),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.text('View all videos'));
    await tester.pumpAndSettle();
    expect(destination, AppDestination.allVideos);
    final selectedColor = VpflTheme.light
        .extension<VpflThemeExtension>()!
        .sidebarSelected;
    Material sidebarMaterial(String label) => tester.widget<Material>(
      find.descendant(
        of: find.byTooltip(label),
        matching: find.byType(Material),
      ),
    );
    expect(sidebarMaterial('All Videos').color, selectedColor);
    expect(sidebarMaterial('Home').color, Colors.transparent);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(shell());
    await tester.pumpAndSettle();
    expect(
      find.text('Videos from your saved folders will appear here.'),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    // Drift closes canceled query streams on the next timer turn.
    await tester.pump(const Duration(microseconds: 1));
  });

  for (final target in ['All Videos', 'Settings', 'Home']) {
    testWidgets('details panel closes when navigating to $target', (
      tester,
    ) async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(database),
            playbackServiceProvider.overrideWithValue(_IdlePlayback()),
            recentPlaybackProvider.overrideWith(
              (ref) => Stream.value([
                PlaybackHistory(
                  uri: 'file:///nonexistent/details.mp4',
                  displayName: 'details.mp4',
                  lastOpenedAt: DateTime(2026),
                  positionMs: 0,
                  durationMs: 1000,
                  watchCount: 1,
                  completed: false,
                ),
              ]),
            ),
          ],
          child: MaterialApp(
            theme: VpflTheme.light,
            home: AppShell(
              initialDestination: target == 'Home'
                  ? AppDestination.settings
                  : AppDestination.home,
              themeMode: ThemeMode.light,
              onThemeModeChanged: (_) {},
              historyEnabled: true,
              resumeEnabled: true,
              onHistoryEnabledChanged: (_) {},
              onResumeEnabledChanged: (_) {},
              onOpenMedia: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (target == 'Home') {
        await tester.tap(find.byTooltip('Home'));
        await tester.pumpAndSettle();
      }
      final mouse = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryButton,
      );
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.down(tester.getCenter(find.text('details.mp4')));
      await mouse.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show details'));
      await tester.pumpAndSettle();
      expect(find.byType(VideoDetailsPanel), findsOneWidget);

      if (target != 'Home') {
        await tester.tap(find.byTooltip(target));
      } else {
        await tester.tap(find.byTooltip('Settings'));
      }
      await tester.pumpAndSettle();
      expect(find.byType(VideoDetailsPanel), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(microseconds: 1));
    });
  }

  testWidgets('sidebar navigates between the main sections', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_testApp());

    expect(find.text('Recent videos'), findsOneWidget);

    await tester.tap(find.byTooltip('All Videos'));
    await tester.pumpAndSettle();
    expect(
      find.text('Videos from your saved folders will appear here.'),
      findsOneWidget,
    );

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Appearance'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('appearance setting changes between system and dark theme', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(_testApp());
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );

    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.light,
    );

    await tester.tap(find.text('System'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('theme and playback choices persist across app restart', (
    tester,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    addTearDown(database.close);
    Widget app() => ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        recentPlaybackProvider.overrideWith((ref) => Stream.value(const [])),
      ],
      child: const VpflApp(initialMediaUri: null, startupError: null),
    );

    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.tap(find.byKey(const Key('history-enabled-setting')));
    await tester.tap(find.byKey(const Key('resume-enabled-setting')));
    await tester.pumpAndSettle();
    final settings = SettingsRepository(database);
    expect(await settings.getValue('themeMode'), 'dark');
    expect(
      await settings.getBool('historyEnabled', defaultValue: true),
      isFalse,
    );
    expect(
      await settings.getBool('resumeEnabled', defaultValue: true),
      isFalse,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('history-enabled-setting')),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<SwitchListTile>(
            find.byKey(const Key('resume-enabled-setting')),
          )
          .value,
      isFalse,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('system theme follows light and dark desktop brightness', (
    tester,
  ) async {
    addTearDown(
      tester.binding.platformDispatcher.clearPlatformBrightnessTestValue,
    );
    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.light;
    await tester.pumpWidget(_testApp());
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Settings'))).brightness,
      Brightness.light,
    );

    tester.binding.platformDispatcher.platformBrightnessTestValue =
        Brightness.dark;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Settings'))).brightness,
      Brightness.dark,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('top bar shows the logo, title, and appearance menu', (
    WidgetTester tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_testApp());

    expect(find.byKey(const Key('open-file-button')), findsOneWidget);
    expect(find.text('VPFL'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(tester.widget<Image>(find.byType(Image)).semanticLabel, 'VPFL logo');
    final brand = tester.widget<Text>(find.text('VPFL'));
    expect(
      brand.style,
      Theme.of(tester.element(find.text('VPFL'))).textTheme.titleMedium,
    );
    await tester.tap(find.byKey(const Key('quick-appearance-menu')));
    await tester.pumpAndSettle();
    expect(find.text('Dark appearance'), findsOneWidget);
    await tester.tap(find.text('Dark appearance'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('top-bar-settings-button')), findsNothing);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Playback history'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('only the selected saved folder is highlighted', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final folders = [
      SavedFolder(
        id: 1,
        path: '/missing/data',
        displayName: 'data',
        addedAt: DateTime(2026),
      ),
      SavedFolder(
        id: 2,
        path: '/missing/downloads',
        displayName: 'Downloads',
        addedAt: DateTime(2026),
      ),
      SavedFolder(
        id: 3,
        path: '/missing/minty',
        displayName: 'minty',
        addedAt: DateTime(2026),
      ),
    ];
    await tester.pumpWidget(_testApp(folders: folders));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byTooltip('Home'),
        matching: find.byIcon(LucideIcons.house),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byTooltip('Add Folder'),
        matching: find.byIcon(LucideIcons.folderPlus),
      ),
      findsOneWidget,
    );
    for (final folder in folders) {
      expect(
        find.descendant(
          of: find.byTooltip(folder.displayName),
          matching: find.byIcon(LucideIcons.folderBookmark),
        ),
        findsOneWidget,
      );
    }

    expect(_selectedNavigationLabels(tester), ['Home']);
    await tester.tap(find.byTooltip('data'));
    await tester.pumpAndSettle();
    expect(_selectedNavigationLabels(tester), ['data']);

    await tester.tap(find.byTooltip('Downloads'));
    await tester.pumpAndSettle();
    expect(_selectedNavigationLabels(tester), ['Downloads']);

    await tester.tap(find.byTooltip('All Videos'));
    await tester.pumpAndSettle();
    expect(_selectedNavigationLabels(tester), ['All Videos']);

    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(_selectedNavigationLabels(tester), ['Settings']);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}

List<String> _selectedNavigationLabels(WidgetTester tester) {
  final selected = <String>[];
  for (final label in [
    'Home',
    'All Videos',
    'Add Folder',
    'data',
    'Downloads',
    'minty',
    'Settings',
  ]) {
    final material = tester.widget<Material>(
      find
          .descendant(
            of: find.byTooltip(label),
            matching: find.byType(Material),
          )
          .first,
    );
    if (material.color != Colors.transparent) selected.add(label);
  }
  return selected;
}

Widget _testApp({List<SavedFolder> folders = const []}) => ProviderScope(
  overrides: [
    recentPlaybackProvider.overrideWith((ref) => Stream.value(const [])),
    if (folders.isNotEmpty)
      savedFoldersProvider.overrideWith((ref) => Stream.value(folders)),
    appDatabaseProvider.overrideWith((ref) {
      final AppDatabase database = AppDatabase(NativeDatabase.memory());
      ref.onDispose(() => database.close());
      return database;
    }),
  ],
  child: const VpflApp(initialMediaUri: null, startupError: null),
);

/// A playback service with no loaded media; metadata inspection never reads
/// from it because the files in these tests are not active.
class _IdlePlayback implements PlaybackService {
  @override
  String? get loadedMediaUri => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _RecordingScanner implements LibraryScanner {
  final scans = <int>[];

  @override
  Future<int> scan(SavedFolder folder) async {
    scans.add(folder.id);
    return 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
