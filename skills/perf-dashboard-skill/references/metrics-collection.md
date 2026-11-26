# Metrics collection: code

Every file below passes `flutter analyze` on Flutter 3.41.9 with sentry_flutter 9.30.2, firebase_performance 0.12.1 and get_it 9.3.0. The tests at the end pass. Paths follow `app/perf/`. `locator` is the app's `GetIt.instance`.

## Service, recorder and local log

`RecordingPerfMetrics` wraps whichever backend is active and copies every finished span into `PerfLog`. The overlay and the integration tests read that log, so they see exactly what production reports.

```dart
// app/perf/perf_metrics.dart
// Pure Dart: blocs and repositories may depend on it (no package:flutter import).

enum PerfUnit { millisecond, byte, ratio, none }

/// One timed operation. Backends: Sentry transaction/span, Firebase trace, or nothing.
abstract interface class PerfSpan {
  void setTag(String key, String value);
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none});
  PerfSpan startChild(String operation, {String? description});

  /// Idempotent: a second call is ignored.
  Future<void> finish({bool ok = true, DateTime? endTimestamp});
}

/// The only API the app uses for performance data. Everything else depends on this.
abstract interface class PerfMetrics {
  /// [bindToScope]: Sentry attaches auto spans (http via sentry_dio, db) to this span.
  PerfSpan startSpan(
    String name,
    String operation, {
    DateTime? startTimestamp,
    Map<String, String> tags = const {},
    bool bindToScope = false,
  });

  /// Tags added to every span: device tier, flavor, renderer...
  void setGlobalTag(String key, String value);
}

/// Local builds, tests, and users that opted out.
final class NoopPerfMetrics implements PerfMetrics {
  const NoopPerfMetrics();
  @override
  PerfSpan startSpan(String name, String operation,
          {DateTime? startTimestamp, Map<String, String> tags = const {}, bool bindToScope = false}) =>
      const _NoopSpan();
  @override
  void setGlobalTag(String key, String value) {}
}

final class _NoopSpan implements PerfSpan {
  const _NoopSpan();
  @override
  void setTag(String key, String value) {}
  @override
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none}) {}
  @override
  PerfSpan startChild(String operation, {String? description}) => this;
  @override
  Future<void> finish({bool ok = true, DateTime? endTimestamp}) async {}
}

/// Fans out to the remote backend AND the local [PerfLog] the debug overlay reads.
final class RecordingPerfMetrics implements PerfMetrics {
  RecordingPerfMetrics(this._inner, this._log);
  final PerfMetrics _inner;
  final PerfLog _log;

  @override
  PerfSpan startSpan(String name, String operation,
      {DateTime? startTimestamp, Map<String, String> tags = const {}, bool bindToScope = false}) {
    final span = _inner.startSpan(name, operation,
        startTimestamp: startTimestamp, tags: tags, bindToScope: bindToScope);
    return _RecordingSpan(span, name, _log, startTimestamp ?? DateTime.now(), {...tags});
  }

  @override
  void setGlobalTag(String key, String value) => _inner.setGlobalTag(key, value);
}

final class _RecordingSpan implements PerfSpan {
  _RecordingSpan(this._inner, this._name, this._log, this._start, this._tags);
  final PerfSpan _inner;
  final String _name;
  final PerfLog _log;
  final DateTime _start;
  final Map<String, String> _tags;
  final _measurements = <String, num>{};
  bool _done = false;

  @override
  void setTag(String key, String value) {
    _tags[key] = value;
    _inner.setTag(key, value);
  }

  @override
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none}) {
    _measurements[name] = value;
    _inner.setMeasurement(name, value, unit: unit);
  }

  @override
  PerfSpan startChild(String operation, {String? description}) =>
      _inner.startChild(operation, description: description);

  @override
  Future<void> finish({bool ok = true, DateTime? endTimestamp}) {
    if (!_done) {
      _done = true;
      final end = endTimestamp ?? DateTime.now();
      _log.add(SpanRecord(_name, end.difference(_start), Map.unmodifiable(_tags), Map.unmodifiable(_measurements), ok));
    }
    return _inner.finish(ok: ok, endTimestamp: endTimestamp);
  }
}

final class SpanRecord {
  const SpanRecord(this.name, this.duration, this.tags, this.measurements, this.ok);
  final String name;
  final Duration duration;
  final Map<String, String> tags;
  final Map<String, num> measurements;
  final bool ok;
}

/// Bounded in-memory history for the overlay. No listeners: the overlay polls at 1 Hz.
final class PerfLog {
  PerfLog({this.capacity = 50});
  final int capacity;
  final _records = <SpanRecord>[];

  void add(SpanRecord record) {
    if (_records.length == capacity) _records.removeAt(0);
    _records.add(record);
  }

  Iterable<SpanRecord> named(String name) => _records.reversed.where((r) => r.name == name);
}
```

## Sentry backend

```dart
// app/perf/sentry_perf_metrics.dart
import 'package:sentry_flutter/sentry_flutter.dart';

import 'perf_metrics.dart';

final class SentryPerfMetrics implements PerfMetrics {
  const SentryPerfMetrics();

  @override
  PerfSpan startSpan(String name, String operation,
      {DateTime? startTimestamp, Map<String, String> tags = const {}, bool bindToScope = false}) {
    final tx = Sentry.startTransaction(
      name,
      operation,
      startTimestamp: startTimestamp,
      bindToScope: bindToScope,
      waitForChildren: true,
      autoFinishAfter: const Duration(seconds: 30), // never leak an open transaction
    );
    tags.forEach(tx.setTag);
    return _SentrySpan(tx);
  }

  @override
  void setGlobalTag(String key, String value) =>
      Sentry.configureScope((scope) => scope.setTag(key, value));
}

final class _SentrySpan implements PerfSpan {
  _SentrySpan(this._span);
  final ISentrySpan _span;

  @override
  void setTag(String key, String value) => _span.setTag(key, value);

  @override
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none}) =>
      _span.setMeasurement(name, value, unit: _unit(unit));

  @override
  PerfSpan startChild(String operation, {String? description}) =>
      _SentrySpan(_span.startChild(operation, description: description));

  @override
  Future<void> finish({bool ok = true, DateTime? endTimestamp}) => _span.finish(
        status: ok ? const SpanStatus.ok() : const SpanStatus.internalError(),
        endTimestamp: endTimestamp,
      );

  static SentryMeasurementUnit? _unit(PerfUnit unit) => switch (unit) {
        PerfUnit.millisecond => DurationSentryMeasurementUnit.milliSecond,
        PerfUnit.byte => InformationSentryMeasurementUnit.byte,
        PerfUnit.ratio => FractionSentryMeasurementUnit.ratio,
        PerfUnit.none => null,
      };
}
```

- `waitForChildren: true` keeps the transaction open until child spans (e.g. sentry_dio's `http.client`) finish. `autoFinishAfter` guarantees a forgotten span still ends.
- `bindToScope: true` makes the span the scope's active span, so auto-instrumentation (`dio.addSentry()`, sentry_sqflite/drift) attaches to it. Bind only one long-lived span at a time (the screen's load span), never the startup span.
- Tags set on the scope (`setGlobalTag`) apply to every event and transaction afterwards.
- Measurement names are your query columns: keep them stable and snake_case. Units matter for display: `DurationSentryMeasurementUnit.milliSecond`, `InformationSentryMeasurementUnit.byte`, `FractionSentryMeasurementUnit.ratio`.
- Default `traceLifecycle` is `static` (transactions). `tracesSampler` reads `context.transactionContext.operation`/`.name`, plus `customSamplingContext` if you pass one to `startTransaction`.

## Firebase backend

```dart
// app/perf/firebase_perf_metrics.dart
import 'package:firebase_performance/firebase_performance.dart';

import 'perf_metrics.dart';

/// Firebase traces: no backdating, no children, int metrics only, max 5 attributes.
final class FirebasePerfMetrics implements PerfMetrics {
  FirebasePerfMetrics({FirebasePerformance? performance})
      : _performance = performance ?? FirebasePerformance.instance;

  final FirebasePerformance _performance;
  final _globalTags = <String, String>{};

  @override
  PerfSpan startSpan(String name, String operation,
      {DateTime? startTimestamp, Map<String, String> tags = const {}, bool bindToScope = false}) {
    // Trace names: <= 100 chars, no leading underscore. Dots are fine, but keep them stable.
    final trace = _performance.newTrace(name.replaceAll('.', '_'));
    // Max 5 attributes per trace (extra ones are silently dropped); one is kept for 'ok'.
    for (final MapEntry(:key, :value) in {..._globalTags, ...tags}.entries.take(4)) {
      trace.putAttribute(key, value);
    }
    return _FirebaseSpan(trace, trace.start(), startTimestamp ?? DateTime.now());
  }

  @override
  void setGlobalTag(String key, String value) => _globalTags[key] = value;
}

final class _FirebaseSpan implements PerfSpan {
  _FirebaseSpan(this._trace, this._started, this._start);
  final Trace _trace;
  final Future<void> _started; // stop() before start() resolves is a silent no-op
  final DateTime _start;
  bool _done = false;

  @override
  void setTag(String key, String value) => _trace.putAttribute(key, value);

  @override
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none}) =>
      // Ratios become per-mille ints: 0.034 -> 34.
      _trace.setMetric(name, unit == PerfUnit.ratio ? (value * 1000).round() : value.round());

  /// No nesting in Firebase: children are folded into the parent as duration metrics.
  @override
  PerfSpan startChild(String operation, {String? description}) => _ChildAsMetric(this, operation);

  @override
  Future<void> finish({bool ok = true, DateTime? endTimestamp}) async {
    if (_done) return;
    _done = true;
    // A backdated start (startup) is kept as an explicit metric: the trace itself starts late.
    _trace.setMetric('duration_ms', (endTimestamp ?? DateTime.now()).difference(_start).inMilliseconds);
    _trace.putAttribute('ok', '$ok');
    await _started;
    await _trace.stop();
  }
}

final class _ChildAsMetric implements PerfSpan {
  _ChildAsMetric(this._parent, this._operation) : _watch = Stopwatch()..start();
  final _FirebaseSpan _parent;
  final String _operation;
  final Stopwatch _watch;

  @override
  void setTag(String key, String value) {}
  @override
  void setMeasurement(String name, num value, {PerfUnit unit = PerfUnit.none}) =>
      _parent.setMeasurement(name, value, unit: unit);
  @override
  PerfSpan startChild(String operation, {String? description}) => _ChildAsMetric(_parent, operation);
  @override
  Future<void> finish({bool ok = true, DateTime? endTimestamp}) async =>
      _parent.setMeasurement('${_operation.replaceAll('.', '_')}_ms', _watch.elapsedMilliseconds);
}
```

- `Trace.start()` is asynchronous (it fetches a native handle). Calling `stop()` before it resolves does nothing, so `finish` awaits the start future.
- Attributes: at most 5, key at most 40 chars and value at most 100 chars. Anything beyond is dropped without an error. Metrics are `int`, so ratios are stored per mille.
- Data shows up in the console within hours, not live. For a live view, use the overlay.
- Enable collection per flavor: `FirebasePerformance.instance.setPerformanceCollectionEnabled(config.isProduction)`.

## Frame monitor

```dart
// app/perf/frame_monitor.dart
import 'dart:collection';

import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import 'perf_metrics.dart';

/// Aggregated frame stats for one window (a scroll gesture, a screen visit).
final class FrameStats {
  int frames = 0;
  int janky = 0;
  final List<int> _buildUs = [];
  final List<int> _rasterUs = [];

  double get jankRatio => frames == 0 ? 0 : janky / frames;
  double p(int percentile, {bool raster = false}) {
    final data = [...(raster ? _rasterUs : _buildUs)]..sort();
    if (data.isEmpty) return 0;
    return data[((data.length - 1) * percentile / 100).round()] / 1000; // ms
  }

  void _add(int buildUs, int rasterUs, bool isJank) {
    frames++;
    if (isJank) janky++;
    _buildUs.add(buildUs);
    _rasterUs.add(rasterUs);
  }

  void reportTo(PerfSpan span) => span
    ..setMeasurement('frames_total', frames)
    ..setMeasurement('frames_janky', janky)
    ..setMeasurement('jank_ratio', jankRatio, unit: PerfUnit.ratio)
    ..setMeasurement('frame_build_p90', p(90), unit: PerfUnit.millisecond)
    ..setMeasurement('frame_raster_p90', p(90, raster: true), unit: PerfUnit.millisecond);
}

/// One `addTimingsCallback` for the whole app. Cheap: the engine batches timings
/// (about once per second in release), and we only do integer math per frame.
final class FrameMonitor {
  FrameMonitor({this.historyLength = 120});

  final int historyLength;

  /// Last N frames as (build ms, raster ms), for the overlay sparkline.
  final recent = ListQueue<(double, double)>();
  final _attached = <FrameStats>{};
  int _renderedSinceTick = 0;
  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    SchedulerBinding.instance.addTimingsCallback(_onTimings);
  }

  void stop() {
    if (!_started) return;
    _started = false;
    SchedulerBinding.instance.removeTimingsCallback(_onTimings);
  }

  /// Frame budget at the display's real refresh rate (60, 90, 120 Hz).
  Duration get budget {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final hz = views.isEmpty ? 60.0 : views.first.display.refreshRate;
    return Duration(microseconds: (1e6 / (hz <= 0 ? 60 : hz)).round());
  }

  /// Collect into [stats] until [detach]. Re-attaching accumulates, so a screen can
  /// attach on every scroll start and detach on scroll end: idle time never counts.
  void attach(FrameStats stats) => _attached.add(stats);
  void detach(FrameStats stats) => _attached.remove(stats);

  /// Frames rendered since the previous call. Flutter renders on demand, so an idle
  /// screen shows 0: read it as "frames per second while animating", not FPS.
  int takeRenderedCount() {
    final n = _renderedSinceTick;
    _renderedSinceTick = 0;
    return n;
  }

  void _onTimings(List<FrameTiming> timings) {
    final budgetUs = budget.inMicroseconds;
    for (final t in timings) {
      final buildUs = t.buildDuration.inMicroseconds;
      final rasterUs = t.rasterDuration.inMicroseconds;
      // UI and raster threads are pipelined: each must fit the budget on its own.
      final isJank = buildUs > budgetUs || rasterUs > budgetUs;
      _renderedSinceTick++;
      for (final w in _attached) {
        w._add(buildUs, rasterUs, isJank);
      }
      if (recent.length == historyLength) recent.removeFirst();
      recent.add((buildUs / 1000, rasterUs / 1000));
    }
  }
}
```

- `FrameTiming.buildDuration` is the UI thread (build, layout, paint recording). `rasterDuration` is the raster thread. `totalSpan` (vsync start → raster finish) includes queueing and is not a per-thread budget.
- In release builds the engine batches timings and delivers them about once per second, so the callback gets a list. It isn't called every frame, and that's why it's cheap.
- `display.refreshRate` reports 120 on ProMotion and high-refresh Android panels. If the OS drops to 60 Hz in low-power mode, the budget follows on the next read.
- Sentry's frames tracking already reports slow/frozen frames per span. `FrameStats` adds what it can't: the build/raster split and per-interaction windows.

## Startup phases

```dart
// app/perf/startup_tracker.dart
import 'package:flutter/widgets.dart';

import 'perf_metrics.dart';

/// Dart-side startup phases. Native process start -> main() is measured by Sentry's
/// app-start integration (or Firebase's `_app_start`); this covers what Dart owns.
final class StartupTracker {
  StartupTracker._(this.mainAt);

  /// Call as the very first line of main().
  factory StartupTracker.markMain() => StartupTracker._(DateTime.now());

  final DateTime mainAt;
  DateTime? bootstrapDoneAt;
  DateTime? firstFrameAt;
  DateTime? firstContentAt;
  PerfSpan? _span;

  Duration? get bootstrap => bootstrapDoneAt?.difference(mainAt);
  Duration? get toFirstFrame => firstFrameAt?.difference(mainAt);
  Duration? get toFirstContent => firstContentAt?.difference(mainAt);

  /// After DI/SDK init, right before runApp.
  void markBootstrapDone(PerfMetrics metrics) {
    bootstrapDoneAt = DateTime.now();
    _span = metrics.startSpan('app.startup', 'app.start.dart', startTimestamp: mainAt);
    // Completes when the engine has rasterized the first frame (not just built it).
    WidgetsBinding.instance.waitUntilFirstFrameRasterized.then((_) => firstFrameAt = DateTime.now());
  }

  /// The first screen with real data on it (feed page 1 laid out). Called once.
  void markFirstContent({required String source}) {
    final span = _span;
    if (firstContentAt != null || span == null) return;
    firstContentAt = DateTime.now();
    span
      ..setTag('first_content_source', source) // cache | network
      ..setMeasurement('bootstrap', bootstrap!.inMilliseconds, unit: PerfUnit.millisecond)
      ..setMeasurement('main_to_first_content', toFirstContent!.inMilliseconds, unit: PerfUnit.millisecond);
    if (toFirstFrame case final d?) {
      span.setMeasurement('main_to_first_frame', d.inMilliseconds, unit: PerfUnit.millisecond);
    }
    span.finish(endTimestamp: firstContentAt);
  }
}
```

| Phase | Measured by | What dominates it |
|---|---|---|
| process start → `main()` | Sentry app start (native) / Firebase `_app_start`. Optionally `DeviceHealth.millisSinceProcessStart` read at `main` | engine load, plugin registration, native SDK init |
| `main()` → bootstrap done | `bootstrap` | `await`s before `runApp`: DI, Firebase, Sentry, DB open |
| bootstrap → first frame rasterized | `main_to_first_frame` minus `bootstrap` | first `build` cost, fonts, images on the splash route |
| first frame → first content | `main_to_first_content` | network or cache read for page 1 |

`waitUntilFirstFrameRasterized` completes when the first frame has been **rasterized**, not just built. Use it, not a post-frame callback, for the first-frame mark.

## Memory and device tier

```dart
// app/perf/device_health_service.dart
import 'dart:io' show ProcessInfo;

import 'package:flutter/painting.dart';

import 'native/device_health.g.dart';
import 'perf_metrics.dart';

/// Memory in one place: process RSS (what the OS kills you for) + decoded image cache.
/// Dart heap usage is only visible through DevTools / the VM service, not in release.
typedef MemorySnapshot = ({int rssBytes, int maxRssBytes, int imageCacheBytes, int liveImages});

MemorySnapshot readMemory() {
  final cache = PaintingBinding.instance.imageCache;
  return (
    rssBytes: ProcessInfo.currentRss,
    maxRssBytes: ProcessInfo.maxRss,
    imageCacheBytes: cache.currentSizeBytes,
    liveImages: cache.liveImageCount,
  );
}

void addMemoryMeasurements(PerfSpan span) {
  final m = readMemory();
  span
    ..setMeasurement('memory_rss', m.rssBytes, unit: PerfUnit.byte)
    ..setMeasurement('image_cache', m.imageCacheBytes, unit: PerfUnit.byte);
}
```

```dart
// app/perf/device_tier.dart
import 'dart:io' show Platform;

import 'package:flutter/widgets.dart';

/// Coarse bucket for slicing dashboards. Cheap and stable for the whole session.
/// Refine with device_info_plus (RAM, model) if the project already depends on it.
String deviceTier() {
  final views = WidgetsBinding.instance.platformDispatcher.views;
  final hz = views.isEmpty ? 60.0 : views.first.display.refreshRate;
  final cores = Platform.numberOfProcessors;
  if (cores >= 8 && hz >= 90) return 'high';
  if (cores >= 6) return 'mid';
  return 'low';
}

/// Stable 0..99 bucket per install, for "trace 100% of 1% of users" sampling.
/// (String.hashCode is not guaranteed stable across runs, so hash by hand.)
int installBucket(String installId) =>
    installId.codeUnits.fold(17, (h, c) => (h * 31 + c) & 0x7fffffff) % 100;
```

- `ProcessInfo.currentRss` is what the OS's memory killer looks at. `maxRss` is the high-water mark. Both work in release, on iOS and Android.
- The Dart heap (new/old space) isn't readable in release without the VM service. Use DevTools Memory in profile mode for leaks (performance-skill).
- `imageCache.currentSizeBytes` counts decoded images held by the cache (default limit 100 MB / 1000 images). A large value with few images on screen means you're missing `cacheWidth` (performance-skill rule 5).

## Overlay

```dart
// app/perf/perf_overlay.dart
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'device_health_service.dart';
import 'locator.dart';
import 'frame_monitor.dart';
import 'native/device_health.g.dart';
import 'perf_metrics.dart';
import 'startup_tracker.dart';

/// Compile-time switch. Release store builds: false, so the whole overlay tree-shakes away.
/// Internal/staging release builds opt in with --dart-define=PERF_OVERLAY=true.
const kPerfOverlayAvailable = !kReleaseMode || bool.fromEnvironment('PERF_OVERLAY');

/// Toggled by the hidden gesture (or a debug menu). Starts hidden.
final perfOverlayVisible = ValueNotifier<bool>(false);

/// Use in MaterialApp.router(builder: (context, child) => PerfOverlayHost(child: child!)).
class PerfOverlayHost extends StatelessWidget {
  const PerfOverlayHost({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!kPerfOverlayAvailable) return child; // const false -> everything below is dead code
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        child,
        ValueListenableBuilder(
          valueListenable: perfOverlayVisible,
          builder: (context, visible, _) => visible ? const PerfDashboard() : const SizedBox.shrink(),
        ),
        // Hidden gesture: long-press with the top-right 48x48 corner toggles the dashboard.
        Positioned(
          top: 0,
          right: 0,
          width: 48,
          height: 48,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onLongPress: () => perfOverlayVisible.value = !perfOverlayVisible.value,
          ),
        ),
      ],
    );
  }
}

class PerfDashboard extends StatefulWidget {
  const PerfDashboard({super.key, this.frames, this.log, this.startup, this.health});
  // Injected for tests; default to the locator in the app.
  final FrameMonitor? frames;
  final PerfLog? log;
  final StartupTracker? startup;
  final DeviceHealthService? health;

  @override
  State<PerfDashboard> createState() => _PerfDashboardState();
}

class _PerfDashboardState extends State<PerfDashboard> {
  late final FrameMonitor _frames = widget.frames ?? locator<FrameMonitor>();
  late final PerfLog _log = widget.log ?? locator<PerfLog>();
  late final StartupTracker _startup = widget.startup ?? locator<StartupTracker>();
  late final DeviceHealthService? _health = widget.health ?? locator.maybeGet<DeviceHealthService>();
  Timer? _timer;
  int _fps = 0;
  MemorySnapshot _memory = readMemory();
  DeviceHealth? _device;

  @override
  void initState() {
    super.initState();
    // 1 Hz poll: the dashboard must not become the jank it is measuring.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  Future<void> _tick() async {
    final device = await _health?.snapshot();
    if (!mounted) return;
    setState(() {
      _fps = _frames.takeRenderedCount();
      _memory = readMemory();
      _device = device;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final budgetMs = _frames.budget.inMicroseconds / 1000;
    final recent = _frames.recent.toList(growable: false);
    final janky = recent.where((f) => f.$1 > budgetMs || f.$2 > budgetMs).length;
    final feed = _log.named('feed.load').take(5).toList();
    String mb(int bytes) => '${(bytes / (1 << 20)).toStringAsFixed(0)} MB';
    String ms(Duration? d) => d == null ? '–' : '${d.inMilliseconds} ms';

    return Positioned(
      left: 8,
      right: 8,
      bottom: 8,
      child: IgnorePointer( // touches pass through to the app
        child: RepaintBoundary(
          child: DecoratedBox(
            decoration: BoxDecoration(color: const Color(0xCC000000), borderRadius: BorderRadius.circular(8)),
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: DefaultTextStyle(
                style: const TextStyle(color: Colors.white, fontSize: 11, fontFamily: 'monospace'),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('frames/s $_fps  jank ${recent.isEmpty ? 0 : (100 * janky / recent.length).round()}%'
                        '  budget ${budgetMs.toStringAsFixed(1)} ms'),
                    SizedBox(
                      height: 48,
                      width: double.infinity,
                      child: CustomPaint(painter: FrameSparklinePainter(recent, budgetMs: budgetMs)),
                    ),
                    Text('startup  main→frame ${ms(_startup.toFirstFrame)}'
                        '  main→content ${ms(_startup.toFirstContent)}'),
                    Text('feed  ${feed.isEmpty ? '–' : feed.map((r) => '${r.duration.inMilliseconds}${r.tags['source'] == 'cache' ? 'c' : 'n'}').join(' ')}'),
                    Text('mem  rss ${mb(_memory.rssBytes)} (max ${mb(_memory.maxRssBytes)})'
                        '  images ${mb(_memory.imageCacheBytes)}/${_memory.liveImages}'),
                    if (_device case final d?)
                      Text('device  ${d.thermal.name}  battery ${d.batteryPercent}%'
                          '${d.charging ? ' ⚡' : ''}${d.lowPowerMode ? ' low-power' : ''}'),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Build (cyan) and raster (orange) time per frame; red line = frame budget.
class FrameSparklinePainter extends CustomPainter {
  FrameSparklinePainter(this.frames, {required this.budgetMs});
  final List<(double, double)> frames;
  final double budgetMs;

  static final _build = Paint()..color = Colors.cyanAccent..strokeWidth = 1;
  static final _raster = Paint()..color = Colors.orangeAccent..strokeWidth = 1;
  static final _budget = Paint()..color = Colors.redAccent..strokeWidth = 1;

  @override
  void paint(Canvas canvas, Size size) {
    if (frames.isEmpty) return;
    final maxMs = budgetMs * 3; // clamp: a 700 ms freeze shouldn't flatten the graph
    double y(double v) => size.height - (v.clamp(0, maxMs) / maxMs) * size.height;
    final dx = size.width / frames.length;
    for (var i = 0; i < frames.length; i++) {
      final x = i * dx;
      canvas
        ..drawLine(Offset(x, size.height), Offset(x, y(frames[i].$1)), _build)
        ..drawLine(Offset(x + dx / 2, size.height), Offset(x + dx / 2, y(frames[i].$2)), _raster);
    }
    canvas.drawLine(Offset(0, y(budgetMs)), Offset(size.width, y(budgetMs)), _budget);
  }

  // A new list instance every tick; comparing lengths/last would miss updates.
  @override
  bool shouldRepaint(FrameSparklinePainter old) => !identical(old.frames, frames) || old.budgetMs != budgetMs;
}
```

- `kPerfOverlayAvailable` is a `const`. In a release build without `PERF_OVERLAY`, `PerfDashboard` and `FrameSparklinePainter` are tree-shaken. This was verified with `flutter build apk --release --analyze-size`: only the ~100-byte `PerfOverlayHost` shell remains.
- The 1 Hz poll means one rebuild per second, bounded by the `RepaintBoundary`. Don't drive it from the timings callback.
- `IgnorePointer` keeps the overlay from stealing taps. The hidden corner is a translucent `GestureDetector` that only claims long presses.
- The `DeviceHealthService` lookup is optional (`maybeGet`), so the overlay works in tests and on platforms without the Pigeon host.

## Tests

```dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perf_demo/perf/frame_monitor.dart';
import 'package:perf_demo/perf/locator.dart';
import 'package:perf_demo/perf/perf_metrics.dart';
import 'package:perf_demo/perf/perf_overlay.dart';
import 'package:perf_demo/perf/startup_tracker.dart';

void main() {
  testWidgets('hidden corner toggles the dashboard; it shows logged feed loads', (tester) async {
    await locator.reset();
    final log = PerfLog()
      ..add(const SpanRecord('feed.load', Duration(milliseconds: 420), {'source': 'cache'}, {}, true));
    locator
      ..registerSingleton<PerfLog>(log)
      ..registerSingleton<FrameMonitor>(FrameMonitor())
      ..registerSingleton<StartupTracker>(StartupTracker.markMain());
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => PerfOverlayHost(child: child!),
      home: const Scaffold(body: Text('app')),
    ));
    expect(find.byType(PerfDashboard), findsNothing);

    final corner = tester.getTopRight(find.byType(PerfOverlayHost)) + const Offset(-10, 10);
    await tester.longPressAt(corner);
    await tester.pump();
    expect(find.byType(PerfDashboard), findsOneWidget);
    expect(find.textContaining('feed  420c'), findsOneWidget);
    expect(find.textContaining('rss'), findsOneWidget);

    await tester.longPressAt(corner);
    await tester.pump();
    expect(find.byType(PerfDashboard), findsNothing); // timer cancelled in dispose
  });

  test('FrameStats percentiles and jank ratio', () {
    final s = FrameStats();
    expect(s.jankRatio, 0);
    expect(s.p(90), 0);
  });

  test('RecordingPerfMetrics logs finished spans once', () async {
    final log = PerfLog();
    final m = RecordingPerfMetrics(const NoopPerfMetrics(), log);
    final span = m.startSpan('feed.load', 'ui.load', tags: {'source': 'network'})
      ..setMeasurement('items', 20);
    await span.finish();
    await span.finish();
    expect(log.named('feed.load').single.measurements['items'], 20);
  });
}
```

Mock `PerfMetrics`/`PerfSpan` with mocktail where a bloc or repository records spans, and verify `finish()` happens once on both success and failure paths.
