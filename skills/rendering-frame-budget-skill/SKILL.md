---
name: rendering-frame-budget-skill
description: Rendering and frame budgets in Flutter (3.41, Impeller), going deeper than performance-skill. Covers budget math per refresh rate (60/90/120 Hz), UI vs raster thread diagnosis, a systematic jank workflow (reproduce on a low-end device in profile mode, read the timeline, classify, fix, re-measure), Impeller first-use costs and expensive operations (BackdropFilter, BackdropGroup, blur, saveLayer, clips), Android Vulkan vs OpenGL ES fallback, rebuild analysis, layout and raster costs (intrinsics, slivers, RepaintBoundary placement), GC jank, and device tiers with adaptive render quality. Use when a screen drops frames on some devices but not others, the timeline shows UI or raster over budget, first-run animations stutter, blur or shadows are slow, or when adding a low-end-device mode. Trigger on jank, dropped frames, raster thread, UI thread, frame budget, ProMotion, Impeller, Vulkan, shader compilation, BackdropFilter, saveLayer, RepaintBoundary, Rebuild Stats, FrameTiming, low-end device, device tier.
---

# Rendering and frame budgets

This goes deeper than `performance-skill` (if installed), which has the general rules: profile mode, `const`, lazy lists, `cacheWidth`, isolates. Here: which thread is over budget, why, and how to fix it per device class. **Every claim about jank needs a profile-mode trace from a real device, and every fix needs a second trace.**

## Frame budget math

| Refresh rate | Budget per frame | Typical devices |
|---|---|---|
| 60 Hz | 16.67 ms | budget Android, older iPhones, most tablets |
| 90 Hz | 11.11 ms | mid-range Android |
| 120 Hz | 8.33 ms | ProMotion iPhones/iPads, flagship Android |

1. **UI and raster threads are pipelined.** Frame N rasterizes while frame N+1 builds. *Each* thread must finish inside the budget. A frame drops when either one is over, not when their sum is.
2. **UI thread** = your Dart isolate: animation tick, `build`, layout, paint (recording display lists), semantics. **Raster thread** = Impeller turning the layer tree into GPU commands. Other threads (platform, IO, image decode workers) don't count against the budget directly but can starve it on 4-core phones.
3. **The budget follows the display, not the device.**
   - iOS ProMotion needs `CADisableMinimumFrameDurationOnPhone = true` in `Info.plist` (the 3.41 template already has it). Without it iPhones are capped at 60 Hz.
   - Android variable refresh: the OS can drop a 120 Hz panel to 60 Hz (battery saver, idle, per-app policy), and some OEMs keep apps at 60 Hz by default. Read the current rate instead of assuming.
   - Higher refresh halves the budget. A screen that fits 60 Hz with 4 ms to spare janks at 120 Hz.
4. **Raster wins compound on low-end devices; UI wins compound everywhere.** A 4-core budget phone is often 3–5x slower on the UI thread than a flagship and has a weaker GPU on top.

```dart
/// Budget per frame for the display the app is on right now.
Duration frameBudgetOf(BuildContext context) {
  final hz = View.of(context).display.refreshRate; // 60, 90, 120 (or 0 if unknown)
  final rate = hz >= 30 ? hz : 60.0;
  return Duration(microseconds: (1e6 / rate).round());
}

/// Logs frames whose UI (build) or raster phase blew the budget, in profile builds.
class JankReporter {
  JankReporter(this.budget);
  Duration budget;

  void start() => SchedulerBinding.instance.addTimingsCallback(_onTimings);
  void stop() => SchedulerBinding.instance.removeTimingsCallback(_onTimings);

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      final ui = t.buildDuration; // UI thread: animate + build + layout + paint
      final raster = t.rasterDuration; // raster thread: Impeller/GPU submission
      if (ui > budget || raster > budget) {
        debugPrint(
          'jank #${t.frameNumber}: ui=${ui.inMicroseconds / 1000}ms '
          'raster=${raster.inMicroseconds / 1000}ms budget=${budget.inMicroseconds / 1000}ms '
          '(${ui > raster ? 'UI' : 'raster'}-bound)',
        );
      }
    }
  }
}
```

Shipping these numbers to a dashboard and failing CI on budgets is `perf-dashboard-skill` (if installed).

## The jank workflow

1. **Reproduce on the weakest device you support**, in profile mode: `flutter run --profile` (plus your `--flavor`/`--dart-define-from-file`). Fresh install for first-run problems (uninstall first; `--purge-persistent-cache` isn't available on stable). Write down the exact gesture and screen.
2. **Record:** DevTools → Performance. Turn on **Enhance Tracing → Track Widget Builds / Track Layouts / Track Paints** only for the second pass (they add overhead). For long sessions, `--trace-to-file=trace.binpb` writes a Perfetto trace; `--trace-systrace` routes to the system tracer (Android systrace / Perfetto, Instruments).
3. **Classify the worst frames** with the table below. Look at the UI and raster bars separately, then at the **Timeline Events** slices inside the frame (`Animate`, `BUILD`, `LAYOUT (root)`, `UPDATING COMPOSITING BITS`, `PAINT (root)`, `COMPOSITING`, `SEMANTICS`, `FINALIZE TREE`). See `references/timeline-reading.md`.
4. **Fix one cause.** Don't batch fixes. You won't know which one helped or which one regressed something.
5. **Re-measure the same gesture on the same device.** Compare p90/p99 frame times and missed frames, not one screenshot of the chart. Keep the trace export (DevTools export button) next to the PR.

| Symptom in the trace | Likely cause | First fix |
|---|---|---|
| UI bar long, `BUILD` dominates, many widget names | Rebuild scope too wide (`setState` high, `MediaQuery.of`, inherited fan-out) | Rebuild analysis below; narrow the listener |
| UI bar long, one `build` slice is fat | Work in `build()` (sorting, formatting, `jsonDecode`) | Move to state holder or `Isolate.run` |
| UI bar long, `LAYOUT (root)` dominates | Intrinsics, `shrinkWrap`, deep `Wrap`/`Table`, text measured many times | Layout section |
| UI bar long, `PAINT (root)` dominates | Huge paint regions, `CustomPainter` doing math per frame | `RepaintBoundary`, `repaint:` listenable |
| UI bar long, `SEMANTICS` dominates | Large semantics tree rebuilt (often with a screen reader on) | Merge/exclude decorative nodes (`accessibility-skill`) |
| UI gap with no framework slices, GC events nearby | Allocation churn → GC pause | Allocation section |
| UI slice from a platform-channel/plugin call | Synchronous decode or big `MethodChannel` payload on the UI isolate | Smaller payloads, background isolate, `BasicMessageChannel` with binary codec |
| Raster bar long, every frame, specific screen | Blur, `saveLayer`, many clips, large shadows, overdraw | Impeller section, More Debugging Options toggles |
| Raster bar long once, on first show of an image | Image decode/upload at full resolution | `cacheWidth`, `precacheImage` before navigation |
| Raster bar long once, on first use of an effect | Offscreen texture allocation, glyph atlas growth, first `FragmentProgram` | Warm the screen behind a route transition; `references/impeller.md` |
| Both bars fine, still visible stutter | Frame pacing, platform view composition, wrong refresh rate, or work on the platform thread | System trace (`--trace-systrace`), check refresh rate |
| Jank only on some Android devices | Impeller fell back to OpenGL ES, or low-RAM device thrashing | Check logcat backend line, device tier |

## Impeller: what "shader jank" means now

1. **Impeller compiles its shaders offline and builds pipelines up front.** iOS is Impeller-only (no Skia opt-out). Android uses Impeller by default on API 29+, preferring **Vulkan**; it falls back to **Impeller on OpenGL ES** when Vulkan is missing or below 1.1, extensions are missing, or the GPU is deny-listed (some MediaTek/PowerVR since 3.29; older Adreno and Adreno 640/650 in 3.41). Android 9 and older always use OpenGL ES.
2. **SkSL warm-up is gone.** There is no `--cache-sksl` in 3.41, and DevTools' "shader compilation" frame marking refers to Skia. Don't add warm-up code.
3. **What still costs on first use:**
   - texture upload of newly decoded images,
   - offscreen render targets for `saveLayer`, blurs and `ShaderMask`,
   - glyph atlas growth for new fonts, sizes or scripts (first CJK/emoji screen),
   - loading custom `FragmentProgram`s.

   These show as one long raster frame, not a pattern.
4. **Expensive every frame, ranked roughly:**
   - `BackdropFilter` (reads back everything behind it, then blurs)
   - `ImageFilter.blur` with large sigma on large areas
   - `saveLayer` triggers (`Opacity` on a subtree, `ShaderMask`, `ColorFiltered`, `Clip.antiAliasWithSaveLayer`)
   - many overlapping anti-aliased `ClipPath`/`ClipRRect`
   - large blurred shadows
   - full-screen gradients redrawn under animating content
5. **Many blurs: share one backdrop.** Several non-overlapping `BackdropFilter`s (frosted list rows, toolbar chips) inside a `BackdropGroup` with `BackdropFilter.grouped` cost roughly one backdrop read. Overlapping filters must not share a group. To blur the widget itself (not what's behind it), use `ImageFiltered`, which is far cheaper.

```dart
class FrostedToolbar extends StatelessWidget {
  const FrostedToolbar({super.key, required this.blur, required this.children});
  final bool blur; // RenderQuality.backdropBlur, see Device tiers
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = ColorScheme.of(context);
    if (!blur) {
      return ColoredBox(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.94),
        child: Row(children: children),
      );
    }
    return BackdropGroup(
      child: Row(
        children: [
          for (final c in children)
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: BackdropFilter.grouped(
                filter: ui.ImageFilter.blur(sigmaX: 12, sigmaY: 12),
                child: ColoredBox(color: scheme.surface.withValues(alpha: 0.6), child: c),
              ),
            ),
        ],
      ),
    );
  }
}
```

6. **Isolate a raster cost with DevTools → Performance → More debugging options:** turn off *Render Clip layers*, *Render Opacity layers* or *Render Physical Shape layers*. If raster time drops, that effect is your cost.
7. **Disable Impeller only to diagnose**, on Android: `flutter run --profile --no-enable-impeller`. If Skia is smooth and Impeller isn't, reduce it to a minimal repro and file an `[Impeller]` issue with device, chip/GPU, backend (Vulkan or OpenGL ES) and a zipped DevTools trace export. Shipping with Impeller turned off is a last resort with an issue link and a removal date. See `references/impeller.md` for backend detection, the manifest flag and the report template.

## Rebuild analysis

1. **Count before you guess.**
   - In debug: DevTools → Performance → **Rebuild Stats** (enable *Count widget builds*) or Track Widget Builds. Counts aren't available in profile mode.
   - `debugPrintRebuildDirtyWidgets = true` prints every rebuild (debug only, noisy).
   - In profile mode: `debugProfileBuildsEnabledUserWidgets = true` (only your widgets, lower overhead) or `debugProfileBuildsEnabled = true` (all widgets), plus `debugProfileLayoutsEnabled` and `debugProfilePaintsEnabled`. These add timeline events and inflate times, so use them to see *what* runs, not how long.
   - `debugRepaintRainbowEnabled = true` (debug) cycles colors on every repaint, which shows paint regions that are too large.
2. **Hidden rebuild sources:**
   - `MediaQuery.of(context)` subscribes to every field, so the keyboard animating rebuilds the screen every frame. Use `sizeOf`, `paddingOf`, `viewInsetsOf`, `textScalerOf`.
   - `Theme.of`, `TextTheme.of`, `ColorScheme.of` inside list items are cheap individually but multiply per item. Read once in the parent's `build` and pass down.
   - An `InheritedWidget`/`InheritedNotifier`/provider at the root whose value changes often (clock, scroll offset, connectivity) rebuilds every dependent. Split it, or depend through a selector (`context.select`, `BlocSelector`, `ref.watch(p.select(...))`).
   - `AnimatedBuilder`/`ListenableBuilder` without `child` rebuilds the whole subtree per tick.
   - `setState` in a Page for a value only one leaf shows (a timer, progress, hover).
   - Streams that emit equal values: add `.distinct()`. Blocs emit only on `!=`, so this matters for raw streams.
   - freezed state with a field that has no value equality (a closure, a `Stream`, a non-freezed class, `DateTime.now()` per emit) makes every emit "different". Deep list equality on huge lists also costs per emit, so keep the list identity stable and compare ids or a version counter (`collection-skill`).
   - New callbacks/objects passed to `const`-capable children every build (`onTap: () => ...` is fine; `style: TextStyle(...)` built per item is waste).
3. **Lock a fix with a test.** `debugOnRebuildDirtyWidget` fires on every rebuild in debug/test builds:

```dart
/// Counts rebuilds per widget type while [body] runs (debug/test only).
Future<Map<Type, int>> countRebuilds(Future<void> Function() body) async {
  final counts = <Type, int>{};
  // The bool is only meaningful with debugPrintRebuildDirtyWidgets; ignore it.
  debugOnRebuildDirtyWidget = (element, _) =>
      counts.update(element.widget.runtimeType, (n) => n + 1, ifAbsent: () => 1);
  try {
    await body();
  } finally {
    debugOnRebuildDirtyWidget = null;
  }
  return counts;
}

testWidgets('HeroBanner ignores keyboard insets', (tester) async {
  Widget app(EdgeInsets insets) => MediaQuery(
        data: MediaQueryData(size: const Size(400, 800), viewInsets: insets),
        child: const Directionality(textDirection: TextDirection.ltr, child: HeroBanner()),
      );
  await tester.pumpWidget(app(EdgeInsets.zero));
  final counts = await countRebuilds(() async {
    await tester.pumpWidget(app(const EdgeInsets.only(bottom: 300)));
  });
  expect(counts[HeroBanner], isNull); // uses MediaQuery.sizeOf, not MediaQuery.of
});
```

4. **Name your own work in the timeline**, so a fat slice has a name instead of "build":

```dart
List<Item> mergePage(List<Item> current, List<Item> page) => Timeline.timeSync(
      'Feed.mergePage',
      () => [...current, ...page.where((p) => current.every((c) => c.id != p.id))],
      arguments: {'current': current.length, 'page': page.length},
    );
```

Use `TimelineTask` (`start`/`instant`/`finish`) for async work that spans frames. Both are from `dart:developer` and cost nearly nothing when not recording.

## Layout costs

1. **Intrinsics are a second layout pass, recursively.** `IntrinsicHeight`/`IntrinsicWidth`, `Table` with `IntrinsicColumnWidth`, and `DataTable` measure children twice or more. Avoid them in list items. Fix the height (`SizedBox(height: …)` + `CrossAxisAlignment.stretch`) or lay out with `Flex` weights.
2. **`shrinkWrap: true` builds every child to measure the list.** A `ListView(shrinkWrap: true)` inside a `Column` inside a `SingleChildScrollView` is a non-lazy list. Use one `CustomScrollView` with `SliverToBoxAdapter`, `SliverList.builder`, `SliverGrid.builder`, `SliverMainAxisGroup` and `PinnedHeaderSliver`/`SliverPersistentHeader`.
3. **Tell the viewport item sizes when you know them.** `itemExtent` (all equal), `prototypeItem` (equal, unknown up front), or **`itemExtentBuilder`** (known per index). Jumping to an index or dragging the scrollbar then lays out only the visible items.

```dart
ListView.builder(
  itemCount: rows.length,
  itemExtentBuilder: (index, dimensions) => switch (rows[index]) {
    Header() => 40,
    Entry() => 72,
  },
  itemBuilder: (context, i) => switch (rows[i]) {
    Header(:final title) => Text(title),
    Entry(:final text) => ListTile(title: Text(text)),
  },
)
```

4. **Text layout is the hidden layout cost.** Many `Text` widgets with `softWrap` plus `TextOverflow.ellipsis` in a grid relayout on every size change. Keep text styles stable (a style change forces relayout), and don't animate font size; use `ScaleTransition`.
5. **`LayoutBuilder` rebuilds on every constraint change.** That's fine at a breakpoint, but it's expensive inside an item that resizes during an animation.

## Raster costs

1. **`RepaintBoundary` is a trade.** It gives the subtree its own layer, so it repaints alone and the rest doesn't repaint with it. Each boundary adds a layer to composite and memory to hold it.
   - **Put one** around a continuously animating thing (spinner, progress ring, video overlay, ticker) and around a static expensive thing next to animating content.
   - **Don't** put one on every list item (scrollables already add boundaries per item), around content that changes every frame anyway, or around the whole screen.
   - Verify with `debugRepaintRainbowEnabled`: only the animating region should cycle colors.
2. **Don't count on the raster cache under Impeller.** Skia cached complex, unchanged pictures as bitmaps. Impeller re-renders display lists each frame and doesn't rely on that heuristic. `CustomPaint.isComplex`/`willChange` and `checkerboardRasterCacheImages` are Skia-era hints. Make the painting cheap rather than relying on it being cached. To freeze something truly static and expensive, render it once into a `ui.Image` (`Picture.toImage` / `RenderRepaintBoundary.toImage`) and draw that.
3. **`CustomPainter`: repaint through a listenable, not a rebuild.** Pass the animation as `repaint:`, keep `Paint` objects as fields, and make `shouldRepaint` compare inputs:

```dart
class RingPainter extends CustomPainter {
  RingPainter({required this.progress, required this.color}) : super(repaint: progress);
  final Animation<double> progress;
  final Color color;

  static final Paint _track = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 6
    ..color = const Color(0x22000000);
  late final Paint _arc = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 6
    ..strokeCap = StrokeCap.round
    ..color = color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    canvas.drawArc(rect.deflate(3), 0, 6.283, false, _track);
    canvas.drawArc(rect.deflate(3), -1.571, 6.283 * progress.value, false, _arc);
  }

  @override
  bool shouldRepaint(RingPainter old) => old.color != color || old.progress != progress;
}
```

4. **Image cost is decode size × count**, plus `filterQuality`.
   - Decode at display pixels (`cacheWidth`, `ResizeImage`).
   - `FilterQuality.low` is enough for thumbnails; `high`/`medium` sampling of large downscales costs more raster time.
   - `debugInvertOversizedImages = true` (debug) inverts the colors of images decoded much larger than displayed.
   - Prefetch the next route's hero image with `precacheImage` during the previous screen.
5. **Overdraw:** stacked full-screen `Container(color:)`, `Scaffold` backgrounds under opaque pages and gradients under lists all cost fill rate, which low-end GPUs have least of. Remove layers that are fully covered.

## GC and allocation jank

1. **Dart's young-generation GC is fast but not free.** Allocating thousands of short-lived objects per frame (new `Paint`, `TextStyle`, `Path`, `List` copies, closures in `paint`/`build`, `toList()` chains in `itemBuilder`) shows as GC events and lumpy UI frames.
2. **Find it:** DevTools → Memory (allocation tracing on a class, GC markers on the chart), and GC events in the timeline near long UI frames.
3. **Fix it:**
   - hoist constants to `static final`/`const`,
   - reuse `Path`s (`path.reset()`) in painters,
   - index into the list instead of `map().toList()` per build,
   - keep big immutable collections stable across emits.
4. **Big data work goes off the UI isolate** (`Isolate.run`, a long-lived worker isolate for streams of work). See `performance-skill`. Sending a huge object graph back still costs a copy on the UI isolate; send compact results (ids, typed data).

## Device tiers and adaptive quality

1. **Classify once at startup from facts, refine with real frame data.**
   - Facts: total RAM, CPU cores (`Platform.numberOfProcessors`), Android SDK, `ActivityManager.isLowRamDevice()` and `Build.VERSION.MEDIA_PERFORMANCE_CLASS` via a small channel, iOS model.
   - Refine: if p90 raster or UI time stays over budget for a session, persist a downgrade.
2. **Expose a `RenderQuality`, not raw tier checks**: `backdropBlur`, `shadows`, `parallax`, `imageScale`, `decorativeAnimations`. Register it in get_it at bootstrap and provide it through an `InheritedWidget`, so widgets read `RenderQualityScope.of(context)` and tests override it per subtree.
3. **Degrade looks, never function:**
   - blur → translucent solid surface,
   - shadows → tonal elevation/border,
   - parallax and decorative loops off,
   - smaller image decodes,
   - shorter or no stagger.

   Reduce-motion (`MediaQuery.disableAnimationsOf`) still wins over tier (`animation-skill`).
4. **Test on a matrix**, at least: one Android Go/≤3 GB device (Android 9/10, so OpenGL ES), one mid Android on Vulkan at 90/120 Hz, one older 60 Hz iPhone, one ProMotion iPhone. Run the same scripted integration test on each, and track per-tier budgets (`perf-dashboard-skill`).

Full classifier, Android channel, iOS model notes and tier tests: `references/device-tiers.md`.

## References

- `references/timeline-reading.md`: reading the DevTools frame chart and timeline slices, which thread each event is on, enhance-tracing options, Perfetto/systrace, custom events, and exporting traces.
- `references/impeller.md`: backends per platform in 3.41, detecting Vulkan vs OpenGL ES at runtime, costly operations and replacements, `ImageFilterConfig` bounded blur, diagnosing with `--no-enable-impeller`, and filing Impeller bugs.
- `references/device-tiers.md`: `DeviceFacts` → `DeviceTier` → `RenderQuality`, the Kotlin channel, get_it + `InheritedWidget` wiring, adaptive widgets, runtime downgrade, and tests.

## Review checklist

- Jank judged from debug mode, a simulator, or a flagship only.
- "Fixes" with no before/after trace, or several fixes in one change.
- `MediaQuery.of`, root-level frequently changing inherited values, `AnimatedBuilder` without `child`.
- `IntrinsicHeight` or `shrinkWrap` lists inside scroll views; variable known heights without `itemExtentBuilder`.
- `BackdropFilter` per list item without `BackdropGroup`, or blur where `ImageFiltered` would do; blur on low tier.
- `RepaintBoundary` everywhere, or nowhere around a spinner.
- `Paint`/`Path`/`TextStyle` allocated in `paint`/`itemBuilder`; `shouldRepaint` returning `true`.
- Shader warm-up or SkSL code left over from Skia days; Impeller disabled in the manifest without an issue link.
- Device checks scattered as `if (Platform.isAndroid && ram < …)` instead of one `RenderQuality`.

Optional, if installed: `performance-skill` (general rules), `perf-dashboard-skill` (metrics, dashboards, CI budgets), `animation-skill` (controllers, reduce motion), `accessibility-skill` (semantics cost), `add-to-app-native-bridges-skill` (platform channels), `get-it-expert`.
