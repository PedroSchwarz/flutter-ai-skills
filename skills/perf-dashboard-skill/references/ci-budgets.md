# CI performance budgets

The pipeline: an integration test runs the feed in **profile mode on a fixed real device**, using a fixture backend. It reports app-level numbers (`feed_tti_ms` from `PerfLog`), FrameTiming percentiles (`watchPerformance`) and a full timeline (`traceAction`). The driver summarizes timelines on the host. A small Dart tool compares the result against `perf/budgets.json` and recent history, then fails the build.

All Dart here passes `flutter analyze` (Flutter 3.41.9), and the checker was run against sample data (pass, absolute-budget fail, history append). The test/driver pair needs a physical device and wasn't run in the sandbox.

## Test

```dart
// integration_test/feed_perf_test.dart
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:perf_demo/perf/frame_monitor.dart';
import 'package:perf_demo/perf/locator.dart';
import 'package:perf_demo/perf/perf_metrics.dart';

// Stand-in for the app under test: in the real project, call your bootstrap with a
// fixture backend (fake repository with fixed latency) so numbers are comparable.
Future<void> pumpPerfApp(WidgetTester tester) async {
  final log = PerfLog();
  await locator.reset();
  locator
    ..registerSingleton<PerfLog>(log)
    ..registerSingleton<PerfMetrics>(RecordingPerfMetrics(const NoopPerfMetrics(), log))
    ..registerSingleton<FrameMonitor>(FrameMonitor()..start());
  final metrics = locator<PerfMetrics>();
  final span = metrics.startSpan('feed.load', 'ui.load')..setTag('source', 'network');
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ListView.builder(
        key: const ValueKey('feed_list'),
        itemCount: 500,
        itemBuilder: (_, i) => ListTile(title: Text('Item $i')),
      ),
    ),
  ));
  WidgetsBinding.instance.addPostFrameCallback((_) => span.finish());
  await tester.pump();
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('feed: cold load and scroll stay within budget', (tester) async {
    await pumpPerfApp(tester);
    await tester.pumpAndSettle();

    // App-level metric from the same PerfLog the overlay reads: no second code path.
    final tti = locator<PerfLog>().named('feed.load').first.duration.inMilliseconds;

    // Frame stats (build/raster p90/p99, missed budgets) from FrameTiming.
    await binding.watchPerformance(() async {
      final list = find.byKey(const ValueKey('feed_list'));
      for (var i = 0; i < 5; i++) {
        await tester.fling(list, const Offset(0, -600), 3000);
        await tester.pumpAndSettle();
      }
    }, reportKey: 'feed_scroll');

    // Full timeline for the same interaction (DevTools-loadable, summarized on the host).
    await binding.traceAction(() async {
      await tester.fling(find.byKey(const ValueKey('feed_list')), const Offset(0, 3000), 4000);
      await tester.pumpAndSettle();
    }, reportKey: 'feed_scroll_timeline');

    binding.reportData = {...?binding.reportData, 'feed_tti_ms': tti};
  });
}
```

- **Deterministic inputs.** Use a fixture repository with fixed latency and payload (e.g. a `FakeFeedRepository` registered in the locator before `runApp`), or a local mock server. Real staging backends make TTI budgets flaky.
- `watchPerformance` waits about 2 s before and after the action so batched `FrameTiming`s flush. Its summary keys include `average_/90th_percentile_/99th_percentile_/worst_frame_build_time_millis`, the same for `_frame_rasterizer_time_millis`, plus `missed_frame_build_budget_count`, `missed_frame_rasterizer_budget_count`, `frame_count`, `new_gen_gc_count` and `old_gen_gc_count`.
- `traceAction` stores the raw timeline. `TimelineSummary` adds vsync lag, frame request pending latency, GPU/memory and refresh-rate stats, and writes a `.timeline.json` you can open in DevTools/Perfetto when a budget fails.
- `binding.reportData` is the channel to the host. Merge into it instead of overwriting the keys that the previous calls set.
- Run several iterations (or several flings) per metric. A single run on a phone varies by ±10%.

## Driver

```dart
// test_driver/perf_driver.dart
import 'package:flutter_driver/flutter_driver.dart' as driver;
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver(
      responseDataCallback: (data) async {
        if (data == null) return;
        // traceAction results are raw timelines: summarize them on the host.
        for (final key in data.keys.where((k) => k.endsWith('_timeline')).toList()) {
          final timeline = driver.Timeline.fromJson(data[key] as Map<String, dynamic>);
          final summary = driver.TimelineSummary.summarize(timeline);
          await summary.writeTimelineToFile(key, pretty: true); // build/<key>.timeline(_summary).json
          data[key] = summary.summaryJson; // keep only the summary in the response file
        }
        await writeResponseData(data); // build/integration_response_data.json
      },
    );
```

## Budgets

```json
// perf/budgets.json (no comments in the real file)
{
  "regression_tolerance": 0.10,
  "devices": {
    "default": {
      "feed_tti_ms": { "max": 1200 },
      "feed_scroll.90th_percentile_frame_build_time_millis": { "max": 8.0 },
      "feed_scroll.90th_percentile_frame_rasterizer_time_millis": { "max": 8.0 },
      "feed_scroll.missed_frame_build_budget_count": { "max": 3 },
      "feed_scroll_timeline.99th_percentile_frame_rasterizer_time_millis": { "max": 16.0 }
    },
    "pixel-6a": {
      "feed_tti_ms": { "max": 900 },
      "feed_scroll.90th_percentile_frame_build_time_millis": { "max": 6.0 },
      "feed_scroll.90th_percentile_frame_rasterizer_time_millis": { "max": 7.0 },
      "feed_scroll.missed_frame_build_budget_count": { "max": 2 },
      "feed_scroll_timeline.99th_percentile_frame_rasterizer_time_millis": { "max": 12.0 }
    }
  }
}
```

- Key = `<reportKey>.<summary key>` or a top-level `reportData` key. The `default` entry applies to devices without their own budgets.
- Start budgets **from measured values + margin** on the CI device, then tighten. The device-agnostic intent (p90 build < 8 ms for 120 Hz headroom, feed TTI < 1200 ms) is the ceiling. Per-device numbers are the real gate.
- `regression_tolerance`: fail when a metric exceeds the median of the last 10 main-branch runs on that device by more than this fraction (needs at least 3 runs).

## Checker

```dart
// tool/check_perf_budgets.dart
// dart run tool/check_perf_budgets.dart --device=pixel-6a --sha=$GITHUB_SHA
import 'dart:convert';
import 'dart:io';

const _resultsPath = 'build/integration_response_data.json';
const _budgetsPath = 'perf/budgets.json';
const _historyPath = 'perf/history.jsonl';

void main(List<String> args) {
  final opts = {
    for (final a in args.where((a) => a.startsWith('--')))
      a.substring(2).split('=').first: a.contains('=') ? a.split('=').last : 'true',
  };
  final device = opts['device'] ?? 'unknown';
  final results = _flatten(jsonDecode(File(_resultsPath).readAsStringSync()) as Map<String, dynamic>);
  final config = jsonDecode(File(_budgetsPath).readAsStringSync()) as Map<String, dynamic>;
  final tolerance = (config['regression_tolerance'] as num?)?.toDouble() ?? 0.10;
  final budgets = (config['devices'] as Map<String, dynamic>)[device] as Map<String, dynamic>? ??
      (config['devices'] as Map<String, dynamic>)['default'] as Map<String, dynamic>;

  final history = File(_historyPath).existsSync()
      ? File(_historyPath)
          .readAsLinesSync()
          .where((l) => l.trim().isNotEmpty)
          .map((l) => jsonDecode(l) as Map<String, dynamic>)
          .where((e) => e['device'] == device)
          .toList()
      : <Map<String, dynamic>>[];
  final recent = history.length > 10 ? history.sublist(history.length - 10) : history;

  final failures = <String>[];
  final tracked = <String, num>{};
  budgets.forEach((metric, rule) {
    final value = results[metric];
    if (value == null) {
      failures.add('$metric: missing from results');
      return;
    }
    tracked[metric] = value;
    final max = (rule as Map<String, dynamic>)['max'] as num;
    if (value > max) failures.add('$metric = $value > budget $max');

    // Relative check against the median of recent runs on the same device.
    final past = [for (final e in recent) ((e['metrics'] as Map)[metric] as num?)].nonNulls.toList()..sort();
    if (past.length >= 3) {
      final median = past[past.length ~/ 2];
      if (median > 0 && value > median * (1 + tolerance)) {
        failures.add('$metric = $value regressed >${(tolerance * 100).round()}% vs median $median');
      }
    }
  });

  // History only grows from main-branch runs (--record), so PRs compare against main.
  if (opts['record'] == 'true') {
    File(_historyPath).writeAsStringSync(
      '${jsonEncode({'sha': opts['sha'], 'device': device, 'at': DateTime.now().toUtc().toIso8601String(), 'metrics': tracked})}\n',
      mode: FileMode.append,
    );
  }

  stdout.writeln(const JsonEncoder.withIndent('  ').convert(tracked));
  if (failures.isNotEmpty) {
    stderr.writeln('Performance budget failures:\n  ${failures.join('\n  ')}');
    exit(1);
  }
}

/// {"feed_scroll": {"90th_...": 6.1}} -> {"feed_scroll.90th_...": 6.1}; lists are dropped.
Map<String, num> _flatten(Map<String, dynamic> json, [String prefix = '']) => {
      for (final MapEntry(:key, :value) in json.entries)
        if (value is num)
          '$prefix$key': value
        else if (value is Map<String, dynamic>)
          ..._flatten(value, '$prefix$key.'),
    };
```

- `--record` appends `{sha, device, at, metrics}` to `perf/history.jsonl`. Only main-branch runs record, so PRs compare against main, and a PR can't move its own baseline.
- Store history where CI can write it: committed by a bot on main, a CI artifact/cache restored before the check, or a small bucket. Plot it (one line per metric per device) to see slow creep that the 10% gate misses.
- Lists such as `frame_build_times` are dropped by `_flatten`. Only scalar metrics are budgeted.

## CI workflow (GitHub Actions, self-hosted device runner)

```yaml
# .github/workflows/perf.yml
name: perf
on:
  pull_request:
  push:
    branches: [main]
jobs:
  perf:
    runs-on: [self-hosted, android-perf]   # runner with the reference phone attached via USB
    steps:
      - uses: actions/checkout@v4
      - uses: subosito/flutter-action@v2
        with: { flutter-version: '3.41.9', channel: stable }
      - run: flutter pub get
      - run: |
          flutter drive --profile --flavor development \
            --dart-define-from-file=config/development.json \
            --driver=test_driver/perf_driver.dart \
            --target=integration_test/feed_perf_test.dart -d "$PERF_DEVICE_ID"
      - run: dart run tool/check_perf_budgets.dart --device=pixel-6a --sha=$GITHUB_SHA ${{ github.ref == 'refs/heads/main' && '--record' || '' }}
      - if: always()
        uses: actions/upload-artifact@v4
        with:
          name: perf-${{ github.sha }}
          path: |
            build/integration_response_data.json
            build/*.timeline*.json
            perf/history.jsonl
```

- **Profile mode** (`--profile`) is required: debug timings are meaningless, and release builds don't allow driving. Disable the overlay and Sentry in this run (no DSN), because both add work.
- Emulators are fine for TTI trends with relative budgets. Frame/raster budgets need a physical device with a fixed OS version, kept charging and cool. Record `thermal` before the run and skip or retry when it isn't `nominal`.
- iOS: the same test runs with `flutter drive -d <udid> --profile` on a Mac runner with a signed device build. Keep separate budgets per platform/device.
- Firebase Test Lab or other device farms can run the integration test, but they don't give you a stable device. Use them for TTI with generous budgets, and the dedicated device for frame budgets.

## When a budget fails

1. Download the artifact and open `<key>.timeline.json` in DevTools (Performance → load) or Perfetto.
2. Build-time regression: find the widget or function in the UI thread slices (performance-skill). Raster regression: look for saveLayer, clips and image decodes (rendering-frame-budget-skill).
3. Re-run once. If it passes, the run was noise: widen the device's tolerance or add iterations instead of retrying blindly.
4. A legitimate cost (new feature): raise the budget in the same PR with a comment explaining why, reviewed like code.
