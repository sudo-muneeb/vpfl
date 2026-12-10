#!/usr/bin/env bash
set -euo pipefail

fixtures=$(realpath "${1:?usage: run_regressions.sh FIXTURE_DIRECTORY}")
sample="$fixtures/regression.mp4"
resume_mkv="$fixtures/regression.mkv"
short="$fixtures/h264_mp4.mp4"
test -f "$sample"
test -f "$resume_mkv"
test -f "$short"
test -f "$fixtures/h264_mkv.mkv"
test -f "$fixtures/vp8_webm.webm"

for suite in linux_playback_test keyboard_shortcuts_linux_test \
             library_open_failure_test deferred_directory_queue_test \
             player_inspector_linux_test \
             recoverable_codec_error_test; do
  echo "Running $suite"
  bash scripts/ci/run_display.sh x11 flutter test "integration_test/$suite.dart" \
    -d linux --dart-define=VPFL_TEST_VIDEO="$sample" --reporter expanded
done

bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/resume_playback_test.dart -d linux \
  --dart-define=VPFL_TEST_VIDEO="$sample" \
  --dart-define=VPFL_TEST_VIDEO_B="$resume_mkv" \
  --dart-define=VPFL_TEST_VIDEO_B_DURATION=45 --reporter expanded

bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/queue_playback_test.dart -d linux \
  --dart-define=VPFL_TEST_VIDEO="$short" --reporter expanded

bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/repeat_one_replay_test.dart -d linux \
  --dart-define=VPFL_TEST_VIDEO="$sample" --reporter expanded

bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/linux_lifecycle_test.dart -d linux \
  --dart-define=VPFL_TEST_VIDEO="$sample" \
  --dart-define=VPFL_TEST_VIDEO_B="$fixtures/h264_mkv.mkv" \
  --dart-define=VPFL_TEST_VIDEO_C="$fixtures/vp8_webm.webm" \
  --dart-define=VPFL_TEST_CYCLES=3 --reporter expanded

VPFL_TEST_XDG_DEFAULTS=1 bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/default_manager_linux_test.dart -d linux --reporter expanded

# A separate paused probe must not disturb the foreground player.
bash scripts/ci/run_display.sh x11 flutter test \
  integration_test/media_metadata_linux_test.dart -d linux \
  --dart-define=VPFL_CI_FIXTURES="$fixtures" --reporter expanded
