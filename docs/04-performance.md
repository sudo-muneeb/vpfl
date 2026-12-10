# VPFL performance rules

Use profile or release builds for measurements. Compare the same build mode,
media, display session, hardware and driver; debug timing is not production
timing. For native checks, start with the [testing guide](06-testing.md).

## Startup and indexing

Initialize Flutter and the required native pieces, open SQLite/settings, and
show the cached Home view before refreshing saved folders. Never wait for a
full filesystem scan to display the window.

Scan asynchronously in batches. Compare file identity first, skip unchanged
files, and remove only records a complete walk proves are missing. Do not read
video files from `build()` or send a UI update for every file. The scanner does
not extract stream metadata; if that changes, inspect only new/changed files
and measure the impact on playback.

Keep new background work bounded. AppShell already deduplicates scans by
folder; Details serializes and cancels inspections. Don't add a speculative
worker pool, cache, or in-flight map. See [architecture](02-architecture.md)
for the current ownership.

## Artwork and library rendering

Use a valid cached image or a placeholder. A successful playback session can
capture a PNG for later use; no background decoder or seeking the foreground
player for artwork. Decode cached images near the requested size with
`cacheWidth` and `cacheHeight`.

Use lazy lists, grids or slivers and bounded queries. Don't build the full
library at once.

## Playback updates and fullscreen

Use media_kit streams for playback state, position, duration, buffering, track
changes, volume, speed, errors and completion. Avoid polling for state that
already arrives as events. Use granular subscriptions such as Riverpod
`select` so position, buffering, and control visibility updates don't rebuild
the library, settings, theme or navigation shell.

While playing, keep the overlay light. Hide inactive controls, pause
nonessential animation, and avoid large full-window blur or opacity effects
unless measured. When idle, avoid background scans, diagnostic polling,
loading loops, and repeating timers or animations.

Report Flutter UI/raster work, native video presentation, and the decoder
separately. A GPU presentation path or a request for hardware decoding
does not prove which decoder actually runs. Record the observed renderer and
decoder names if the backend exposes them.

## Memory and lifecycle

Separate Dart heap, Flutter image cache, process RSS, native playback buffers,
GPU memory, file descriptors, and thread counts where possible. Repeated opens
and closes should settle after warmup instead of continuing to grow.

Don't change the allocator by default. Evaluate alternatives only if native
profiling shows an allocation or fragmentation problem, and use comparable
before/after release measurements.

## Performance test matrix

Exercise idle Home, large-library scrolling, folder scan, 1080p playback and
4K when available, maximized and fullscreen windows, repeated seeks, rapid
source replacement, scanning while playing, and 100 open/close cycles.
Include X11 and Wayland where supported.

## Initial engineering targets

These are targets, not achieved claims.

| Measurement | Initial target |
| --- | --- |
| Warm launch to cached home | <= 1 second |
| Cold launch to cached home | <= 2 seconds |
| First local 1080p frame | <= 1.5 seconds |
| Typical local seek | around 300 ms on reference fixture |
| Idle CPU | < 1% of one CPU core after settling |
| Idle process RSS | <= 180 MiB initial target |
| 1080p process RSS | <= 350 MiB initial target |
| Indexed library | 10,000 items without blocked UI |
| Repeated use | no continuing resource growth after warmup |

Benchmark against the same media in a mature native player when useful. The
[current PR CI](ci/README.md) runs short functional fixtures, not these
performance measurements. Record startup, RSS, CPU, large-library, and
resource growth in comparable release/profile runs on a named machine.
