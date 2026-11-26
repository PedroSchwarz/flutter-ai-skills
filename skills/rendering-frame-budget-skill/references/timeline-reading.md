# Reading the timeline

DevTools 2.54 (bundled with Flutter 3.41.9 / Dart 3.11.5). Open it from the IDE or the URL that `flutter run --profile` prints.

## The Flutter frames chart

- Each frame is two bars: **UI** (left) and **Raster** (right). Frames over budget get a red overlay.
- The chart's target line follows the device refresh rate, but your budget table (SKILL.md) is the source of truth. A 120 Hz device needs 8.3 ms per thread.
- Click a red frame. **Timeline Events** scrolls to it, and **Frame Analysis** shows the phase breakdown with hints. Hints that mention shader compilation only apply to Skia.

## Phase slices on the UI thread (framework names, 3.41)

| Slice | What it is | Over budget usually means |
|---|---|---|
| `Animate` | Ticker callbacks (`AnimationController`s, scroll physics) | Expensive listeners, `setState` in listeners |
| `BUILD` | `buildScope`: every dirty element's `build` | Wide rebuilds, work in `build` |
| `LAYOUT (root)` | `flushLayout` | Intrinsics, `shrinkWrap`, text layout |
| `UPDATING COMPOSITING BITS` | Layer needs recomputed | Many layers toggling (`Opacity` 0↔1, boundaries added/removed) |
| `PAINT (root)` | `flushPaint`: recording display lists | Huge repaint regions, heavy `CustomPainter` |
| `COMPOSITING` | Building the layer tree to send to the engine | Very many layers |
| `SEMANTICS` | Semantics tree update | Big trees, often with TalkBack/VoiceOver on |
| `FINALIZE TREE` | Unmounting deactivated elements, `dispose` | Disposing huge subtrees at once |

With **Enhance Tracing** on (Track Widget Builds / Track Layouts / Track Paints), each slice gets children named after widgets and render objects. The overhead inflates times, so use those names to find *what* runs and the plain trace to see *how long*. The profile-mode equivalents in code:

```dart
/// Profile-mode tracing switches. Call before runApp; they cost time, so they
/// tell you *what* runs, not how long it takes without them.
void enableFrameTracing() {
  debugProfileBuildsEnabledUserWidgets = true; // build events for your widgets only
  debugProfileLayoutsEnabled = true;
  debugProfilePaintsEnabled = true;
}
```

These work in debug and profile builds (they check `!kReleaseMode`). `debugPrintRebuildDirtyWidgets`, `debugRepaintRainbowEnabled` and `debugInvertOversizedImages` are debug-only.

## Raster thread

- Raster slices are engine events. Their names change between engine versions, so don't hard-code them in tooling. Read the duration and the shape: one long frame means a first-use cost, every frame long means a per-frame effect.
- To find which effect costs, use **More debugging options** (Render Clip / Opacity / Physical Shape layers off), re-run the gesture and compare raster times.
- Image decoding runs on worker threads. The GPU upload shows up in the raster frame that first draws the image.

## GC

Enable the GC stream in the Performance view's timeline settings, or watch GC markers in **Memory**. Several GC events inside one long UI frame mean allocation churn (SKILL.md, GC section). One old-generation collection after a big screen opens is normal.

## Custom events

```dart
/// Synchronous work: shows as a named slice inside the UI thread's frame.
List<Item> mergePage(List<Item> current, List<Item> page) => Timeline.timeSync(
      'Feed.mergePage',
      () => [...current, ...page.where((p) => current.every((c) => c.id != p.id))],
      arguments: {'current': current.length, 'page': page.length},
    );

/// Async work spanning frames: a TimelineTask shows as one async flow.
Future<List<Item>> loadFeed(Future<String> Function() fetch) async {
  final task = TimelineTask()..start('Feed.load');
  try {
    final body = await fetch();
    task.instant('Feed.fetched', arguments: {'bytes': body.length});
    return (jsonDecode(body) as List)
        .map((e) => Item((e as Map)['id'] as String, e['title'] as String))
        .toList();
  } finally {
    task.finish();
  }
}
```

Name events `Feature.operation`, so they group and are greppable in exported traces. Pass small `arguments` (counts, sizes); big maps cost time to serialize.

## Platform and system view

When neither bar is over budget but users see stutter:

- `flutter run --profile --trace-systrace` and record with Android Studio's profiler / Perfetto (`ui.perfetto.dev`) or Xcode Instruments. You see Flutter's threads next to RenderThread, SurfaceFlinger, the platform main thread and CPU frequency. That's where frame pacing, a busy platform thread (plugins doing work on main), thermal throttling and platform view composition show up.
- `--trace-to-file=trace.binpb` writes a Perfetto proto trace without DevTools. Combine with `--endless-trace-buffer` for long runs.

## Comparing runs

- Export (button above the frames chart) before and after a fix, and drag either export into DevTools to compare. Attach both to the PR.
- Compare the same gesture on the same device at the same refresh rate. Battery saver, thermal state and a debugger attached all change numbers.
- For numbers instead of charts, use `FrameTiming` (`SchedulerBinding.instance.addTimingsCallback`) or `IntegrationTestWidgetsFlutterBinding.watchPerformance` (performance-skill). Dashboards and CI budgets are `perf-dashboard-skill`.
