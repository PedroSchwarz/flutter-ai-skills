---
name: perf-dashboard-skill
description: Performance dashboard for production Flutter apps (3.41). Covers a `PerfMetrics` service with Sentry, Firebase or no-op backends; frame stats from `addTimingsCallback`; startup phases; feed load time-to-interactive split by cache vs network; memory; battery, thermal and energy via iOS MetricKit and Android power APIs bridged with Pigeon; Sentry transactions and measurements (sentry_flutter 9) or Firebase Performance traces; a debug-only overlay that compiles out of store builds; and CI performance budgets with integration_test. Use when adding performance monitoring, measuring feed load or startup, building an FPS/jank overlay, reporting performance to Sentry or Firebase, tracking battery or thermal state, or failing CI on performance regressions. Trigger on performance dashboard, perf overlay, jank rate, FrameTiming, addTimingsCallback, time to interactive, TTID, TTFD, firebase_performance, MetricKit, battery drain, performance budget, watchPerformance, traceAction.
---

# Performance dashboard

**One collection layer, three consumers.** Collectors (frames, startup, feed, memory, device health) write to a `PerfMetrics` service. It forwards to the production backend (Sentry or Firebase) **and** to an in-memory `PerfLog` that the debug overlay reads, and integration tests read the same log for CI budgets. Never build a second measuring path for the overlay or CI: it will drift from what production reports.

```yaml
dependencies:
  get_it: ^9.3.0
  sentry_flutter: ^9.30.2        # primary backend. 10.x needs Flutter >= 3.44
  # or: firebase_core: ^5.1.0 + firebase_performance: ^0.12.1  (0.12.2 / core 5.2 need Flutter 3.44)
dev_dependencies:
  integration_test: {sdk: flutter}
  flutter_driver: {sdk: flutter}
  pigeon: ^27.3.0                # newer pigeon (>= 27.3.1) doesn't resolve on Flutter 3.41's pinned meta
```

Verified Nov 2026 on Flutter 3.41.9 / Dart 3.11.5: every Dart snippet here and in the references passes `flutter analyze`, the overlay has a widget test, the Pigeon Swift host type-checks against the iOS SDK, and the Kotlin host compiles in an APK build. Keep all `sentry_*` packages on the same version (observability-skill).

## Fit the project first

| The project has | Do this |
|---|---|
| sentry_flutter (observability-skill) | `SentryPerfMetrics` backend. Reuse its `SentryFlutter.init`: add the sampler, TTFD and the Sentry binding below |
| Firebase only | `FirebasePerfMetrics` (`references/metrics-collection.md`). Accept its limits: no nesting, int metrics, 5 attributes |
| No reporter / local / CI | `NoopPerfMetrics` wrapped in `RecordingPerfMetrics`: the overlay and CI still work |
| bloc | Blocs stay Flutter-free. `perf_metrics.dart` is pure Dart, but frame and render timing belong in the **Page** |
| go_router | `GoRouter(observers: [SentryNavigatorObserver()])`. Give routes a `name`: Sentry names TTID/TTFD transactions after `state.name ?? state.path` |
| Flavors (flavors-config-skill) | Overlay on in dev/staging (`--dart-define=PERF_OVERLAY=true`), compiled out of the production store build |

## What to measure

| Metric | Source | Reported as | Starting budget |
|---|---|---|---|
| Cold start (process → first frame) | Sentry app-start integration / Firebase `_app_start` | automatic | p75 < 2 s low tier |
| main → first frame → first content | `StartupTracker` | `app.startup` span, ms measurements | p75 first content < 1.5 s |
| Feed TTI (request → page 1 laid out) | `PerfSpan` owned by the feed Page | `feed.load`, tag `source=cache\|network` | cache < 300 ms, network p75 < 1200 ms |
| Frame build/raster, jank ratio | `FrameMonitor` (`addTimingsCallback`) | overlay; `feed.scroll` span per visit | p90 build and raster < budget, jank < 1% |
| Slow/frozen frames per span | Sentry frames tracking | automatic on every span | frozen = 0 |
| Memory | `ProcessInfo.currentRss`, `imageCache.currentSizeBytes` | measurements on `feed.load` | RSS stable across visits |
| Thermal, battery, low power | Pigeon `DeviceHealthApi` | global tag `thermal`, overlay | context, not a budget |
| Energy drivers (iOS), abnormal exits (Android) | MetricKit, `ApplicationExitInfo` | `energy.daily`, `app.exit` spans | trend per release |

## Rules

1. **Measure in profile or release on real devices.** Debug numbers are noise. The overlay shows debug numbers too: label them, never act on them (performance-skill).
2. **One `PerfMetrics` interface; the vendor lives in one file.** Features depend on `PerfMetrics` from the get_it `locator` (constructor-injected into repositories, `locator<PerfMetrics>()` in Pages). Switching Sentry ↔ Firebase touches only the backend class and bootstrap.
3. **Jank is per thread, at the real refresh rate.** Budget = `1 / display.refreshRate` (8.3 ms at 120 Hz). A frame is janky when **build or raster** exceeds the budget (the threads are pipelined). Don't use `totalSpan`: it includes vsync wait.
4. **Flutter renders on demand.** "FPS" on an idle screen is 0 and means nothing. Report jank **ratio over frames rendered while scrolling or animating**, collected only during scroll (`attach` on `ScrollStartNotification`, `detach` on `ScrollEndNotification`).
5. **TTI ends after the frame with data, not when the response arrives.** Finish the span in `addPostFrameCallback` after the first non-loading state. Tag `source` (cache vs network). Mixing them averages two different distributions into one useless one.
6. **Span names are a fixed vocabulary** (`app.startup`, `feed.load`, `feed.scroll`, `energy.daily`, `app.exit`). Never put ids, queries or user data in names or tags: they explode cardinality and leak PII. Measurements are numbers only.
7. **Tag every span with context that explains outliers:** `device_tier`, `thermal`, flavor/environment, release (automatic in Sentry). A p90 without the device tier can't be acted on.
8. **Sample per install, not per transaction.** Keep a whole session (startup, feed, scroll) or none of it. Rare, high-value spans (`energy.daily`, `app.exit`) are always kept. Development builds: 100%.
9. **Collectors are cheap and never block the first frame.** One timings callback for the app, integer math per frame, no allocation per frame beyond the ring buffer. Native device-health calls start after `waitUntilFirstFrameRasterized`.
10. **The overlay costs nothing in store builds.** It sits behind a `const` (`kPerfOverlayAvailable`), so the tree-shaker removes it (verified with `--analyze-size`: only a ~100-byte host shell remains). When it's visible it polls at 1 Hz, sits in a `RepaintBoundary`, and is wrapped in `IgnorePointer`.
11. **Energy is about drivers, not joules.** Neither iOS nor Android gives a per-app energy number at runtime. Report what drains power (CPU/GPU time, display luminance, location, network, background time on iOS; thermal and exit reasons on Android) and trend them per release. Use Xcode Organizer and Android vitals as the aggregate truth.
12. **CI budgets are per device and relative.** Absolute ceilings catch disasters. A comparison against the median of recent main-branch runs on the same device catches creep (`references/ci-budgets.md`).

## The service

```dart
// app/perf/perf_metrics.dart  (pure Dart: blocs and repositories may import it)
enum PerfUnit { millisecond, byte, ratio, none }

abstract interface class PerfSpan {
  void setTag(String key, String value);
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none});
  PerfSpan startChild(String operation, {String? description});
  Future<void> finish({bool ok = true, DateTime? endTimestamp}); // idempotent
}

abstract interface class PerfMetrics {
  PerfSpan startSpan(String name, String operation,
      {DateTime? startTimestamp, Map<String, String> tags = const {}, bool bindToScope = false});
  void setGlobalTag(String key, String value);
}
```

`NoopPerfMetrics`, `RecordingPerfMetrics` (fan-out to backend + `PerfLog`), `SentryPerfMetrics`, `FirebasePerfMetrics`, `FrameMonitor`, `StartupTracker` and memory helpers are in `references/metrics-collection.md`.

## Bootstrap

```dart
Future<void> main() async {
  final startup = StartupTracker.markMain(); // first line: everything after counts
  final config = AppConfig.fromEnvironment();
  SentryWidgetsFlutterBinding.ensureInitialized(); // not WidgetsFlutterBinding: frames tracking needs it
  final sampled = installBucket(await readInstallId()) < (config.isProduction ? 10 : 100);

  await SentryFlutter.init(
    (options) => options
      ..dsn = config.sentryDsn
      ..environment = config.flavor.name
      ..enableTimeToFullDisplayTracing = true
      ..tracesSampler = (context) {
        if (!sampled) return 0; // per-install: whole sessions or nothing
        return switch (context.transactionContext.operation) {
          'app.energy' || 'app.exit' => 1.0,
          _ => config.isProduction ? 0.5 : 1.0,
        };
      },
    appRunner: () async {
      final log = PerfLog();
      final PerfMetrics metrics = RecordingPerfMetrics(
        config.sentryDsn == null ? const NoopPerfMetrics() : const SentryPerfMetrics(),
        log,
      );
      locator
        ..registerSingleton<StartupTracker>(startup)
        ..registerSingleton<PerfLog>(log)
        ..registerSingleton<PerfMetrics>(metrics)
        ..registerSingleton<FrameMonitor>(FrameMonitor()..start())
        ..registerSingleton<DeviceHealthService>(DeviceHealthService(metrics: metrics));
      metrics.setGlobalTag('device_tier', deviceTier());
      startup.markBootstrapDone(metrics);
      runApp(SentryWidget(child: const App()));
      // After the first frame: nothing native may delay it.
      WidgetsBinding.instance.waitUntilFirstFrameRasterized
          .then((_) => locator<DeviceHealthService>().start());
    },
  );
}
```

- Merge this into the observability-skill bootstrap (same `SentryFlutter.init`). `tracesSampler` replaces `tracesSampleRate`.
- `AppConfig.fromEnvironment` stands for the project's config (flavors-config-skill). `readInstallId` is a random UUID stored once in preferences. It is never the user id.
- Sentry's automatic **app start** (native process start → first frame) is attached to the root route's `ui.load` transaction. `StartupTracker` adds the Dart-side split that Sentry can't see: bootstrap cost vs. waiting for content.
- `MaterialApp.router(builder: (context, child) => PerfOverlayHost(child: child!))` mounts the overlay.

## Feed load and scroll jank (in the Page)

```dart
class _FeedPageState extends State<FeedPage> {
  final _cubit = locator<FeedCubit>();
  final _frames = locator<FrameMonitor>();
  final _scrollStats = FrameStats();
  final _display = SentryFlutter.currentDisplay(); // Sentry TTFD; null when disabled
  late final PerfSpan _loadSpan; // started in initState, never lazily
  bool _firstContentReported = false;

  @override
  void initState() {
    super.initState();
    // bindToScope: sentry_dio's HTTP span nests under feed.load.
    _loadSpan = locator<PerfMetrics>().startSpan('feed.load', 'ui.load', bindToScope: true);
    _cubit.load();
  }

  void _onState(BuildContext context, FeedState state) {
    if (_firstContentReported) return;
    _firstContentReported = true;
    if (state.status == FeedStatus.failure) {
      _loadSpan.finish(ok: false);
      return;
    }
    final source = state.source!.name; // the repository says where page 1 came from
    _loadSpan.setTag('source', source);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      addMemoryMeasurements(_loadSpan);
      _loadSpan.finish();
      _display?.reportFullyDisplayed();
      locator<StartupTracker>().markFirstContent(source: source); // no-op after the first time
    });
  }

  @override
  void dispose() {
    _frames.detach(_scrollStats);
    if (_scrollStats.frames >= 60) { // only visits with real scrolling
      final span = locator<PerfMetrics>().startSpan('feed.scroll', 'ui.scroll');
      _scrollStats.reportTo(span); // frames, janky, jank_ratio, build/raster p90
      span.finish();
    }
    _loadSpan.finish(ok: false); // user left before content; ignored if already finished
    _cubit.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocListener<FeedCubit, FeedState>(
        bloc: _cubit,
        listenWhen: (p, n) => p.status != n.status && n.status != FeedStatus.loading,
        listener: _onState,
        child: NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification) _frames.attach(_scrollStats);
            if (n is ScrollEndNotification) _frames.detach(_scrollStats);
            return false;
          },
          child: const FeedList(), // BlocBuilder + ListView.builder as usual
        ),
      );
}
```

The freezed `FeedState` carries `FeedSource? source` (`cache`/`network`), set by the repository (drift-offline-first-skill for cache-then-network). The cubit never imports Flutter or Sentry.

## Production backends

**Sentry (primary).** `Sentry.startTransaction(name, op, startTimestamp:, bindToScope:, waitForChildren: true, autoFinishAfter: 30s)`. Then `span.setMeasurement(name, value, unit: DurationSentryMeasurementUnit.milliSecond)` (`InformationSentryMeasurementUnit.byte`, `FractionSentryMeasurementUnit.ratio`), and `finish(status:, endTimestamp:)`. You get for free:
- **TTID** per route with `SentryNavigatorObserver`.
- **TTFD** when `enableTimeToFullDisplayTracing = true` and you call `SentryFlutter.currentDisplay()?.reportFullyDisplayed()`. Without that call, TTFD ends after 30 s as `deadline_exceeded`. `SentryDisplayWidget.of(context).reportFullyDisplayed()` is the widget variant.
- **Frames tracking** (`enableFramesTracking`, default on): slow, frozen and total frames and frames delay on every span. It needs `SentryWidgetsFlutterBinding`.
- **App start** measurements.

Custom measurements become queryable columns in Sentry's Performance/Explore views. Global tags go on the scope.

**Firebase Performance (alternative).** `FirebasePerformance.instance.newTrace(name)`, `start()`, `setMetric(name, int)`, `putAttribute` (max 5, longer keys/values silently dropped), `stop()`. Traces can't be backdated or nested, so the backend folds children into `<op>_ms` metrics and records `duration_ms` explicitly. **Await `start()` before `stop()`**: a `stop()` that runs before `start()` resolves is silently dropped (verified in the plugin source). Automatic screen traces see one Flutter Activity/ViewController, not routes, so per-route jank must come from `FrameStats`.

## Energy and thermal

`DeviceHealthApi` (Pigeon) gives a `snapshot()` (thermal level, battery %, charging, low-power mode, ms since process start), drains iOS **MetricKit** daily payloads (CPU/GPU time, display APL, location, cellular/Wi-Fi bytes, foreground/background time, peak memory, scroll hitch ratio, exit counts), and reads Android **ApplicationExitInfo** (ANR, low memory, excessive resource usage) since the last launch. Thermal changes are pushed as a `FlutterApi` event and become the `thermal` global tag, so a jank spike can be traced to a hot device instead of your code. MetricKit must subscribe in `didFinishLaunching`, before the engine exists. Full Pigeon schema, Swift and Kotlin hosts: `references/energy.md` (add-to-app-native-bridges-skill, if installed, goes deeper on Pigeon).

## Debug overlay

`PerfOverlayHost` stacks a `PerfDashboard` over the app. It's toggled by a long-press in the top-right corner (or from a debug menu through `perfOverlayVisible`). It shows:
- frames/s while rendering, jank % and the budget, plus a build/raster sparkline with a budget line
- the startup breakdown
- the last 5 feed loads (`420c` = 420 ms from cache, `n` = network)
- RSS, max RSS, image cache MB and live images
- thermal state, battery and low-power mode

```dart
const kPerfOverlayAvailable = !kReleaseMode || bool.fromEnvironment('PERF_OVERLAY');

class PerfOverlayHost extends StatelessWidget {
  const PerfOverlayHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!kPerfOverlayAvailable) return child; // const false: the rest is tree-shaken
    return Stack(textDirection: TextDirection.ltr, children: [
      child,
      ValueListenableBuilder(
        valueListenable: perfOverlayVisible,
        builder: (_, visible, _) => visible ? const PerfDashboard() : const SizedBox.shrink(),
      ),
      Positioned(top: 0, right: 0, width: 48, height: 48,
        child: GestureDetector(behavior: HitTestBehavior.translucent,
          onLongPress: () => perfOverlayVisible.value = !perfOverlayVisible.value)),
    ]);
  }
}
```

The dashboard widget, `FrameSparklinePainter` and its test are in `references/metrics-collection.md`.

## CI budgets

The integration test drives the feed with a fixture backend. It records `feed_tti_ms` from `PerfLog`, uses `watchPerformance(reportKey: 'feed_scroll')` for FrameTiming percentiles and `traceAction(reportKey: 'feed_scroll_timeline')` for a full timeline. The driver turns timelines into `TimelineSummary` files, and `tool/check_perf_budgets.dart` compares against `perf/budgets.json` (per device + 10% vs. recent median), appends history on main, and exits 1:

```bash
flutter drive --profile --driver=test_driver/perf_driver.dart \
  --target=integration_test/feed_perf_test.dart -d <device-id>
dart run tool/check_perf_budgets.dart --device=pixel-6a --sha=$GITHUB_SHA [--record]
```

Full test, driver, checker, budgets file and workflow: `references/ci-budgets.md`.

## Reading the numbers

| You see | Likely cause | Next step |
|---|---|---|
| Build p90 over budget, raster fine | rebuild scope, work in `build()`, sync parsing | performance-skill rules 1–4, 6. Rebuild tracking in DevTools |
| Raster p90 over budget, build fine | saveLayer, clips, blur, oversized images | performance-skill rules 5, 8. rendering-frame-budget-skill for frame-level analysis |
| Jank only on `device_tier=low` or `thermal>=serious` | CPU throttling | cut work per frame. Check that jank tracks thermal before blaming code |
| `feed.load` slow only for `source=network` | backend/payload size | look at the http child span. Paginate smaller, cache-then-network |
| `feed.load` slow for `source=cache` too | DB query or decode on the UI isolate | `Isolate.run`, indexed queries (drift-offline-first-skill) |
| `main_to_first_frame` high, `bootstrap` high | SDK inits before `runApp` | defer them after the first frame (performance-skill rule 10) |
| RSS grows per feed visit | leaked controllers/subscriptions, image cache | DevTools memory diff. `cacheWidth` on images |
| `energy.daily` cpu/gpu time up between releases | polling timers, animations off-screen, location | diff by release in Organizer; stop work in background |
| `app.exit` `low_memory`/`excessive_resource_usage` | memory peaks, background work | correlate with `peak_memory_mb` and image cache |

Compare **p75/p90 by release, device tier and source**, never global averages. A change counts only if it holds on the same device tier across two releases.

## Pitfalls checklist

- Measuring in debug, or acting on overlay numbers from a debug build.
- `WidgetsFlutterBinding.ensureInitialized()` before `SentryFlutter.init` (frames tracking silently off). Use `SentryWidgetsFlutterBinding`.
- Jank computed against a hard-coded 16 ms on 120 Hz devices, or from `totalSpan`.
- "FPS" including idle time. Per-frame `setState` in the overlay.
- Feed span finished on response instead of after the frame. Cache and network mixed. A `late final` span that starts lazily in `dispose`.
- Ids, queries or emails in span names, tags or measurement names.
- Per-transaction sampling that keeps a feed span without its session's startup span.
- Firebase `stop()` racing `start()`. More than 5 attributes.
- MetricKit subscriber added after launch (payload missed). Thermal events sent from a background thread.
- Overlay gated by a runtime flag only, which ships in store builds.
- CI budgets compared across different devices, or history written by PR runs.

## References

- `references/metrics-collection.md`: `RecordingPerfMetrics`/`PerfLog`, the Sentry and Firebase backends, `FrameMonitor`/`FrameStats`, `StartupTracker`, memory, device tier and sampling, `PerfDashboard` + sparkline, and tests.
- `references/energy.md`: the Pigeon schema, the iOS MetricKit + thermal + battery host (Swift), the Android thermal + battery + `ApplicationExitInfo` host (Kotlin), `DeviceHealthService`, and what to do with Android vitals and Xcode Organizer.
- `references/ci-budgets.md`: the integration test, the driver with `TimelineSummary`, `budgets.json`, `check_perf_budgets.dart`, history storage and a CI workflow.

Optional, if installed: `performance-skill` (fixing what the numbers show), `rendering-frame-budget-skill` (deep jank analysis), `observability-skill` (Sentry init, release tags), `add-to-app-native-bridges-skill` (Pigeon/FFI), `flavors-config-skill`, `bloc-skill`, `drift-offline-first-skill`.
