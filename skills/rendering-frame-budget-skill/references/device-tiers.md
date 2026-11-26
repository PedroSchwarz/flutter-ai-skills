# Device tiers and adaptive render quality

Three steps: **facts** (read from the platform) → **tier** (a pure, testable function) → **`RenderQuality`** (what widgets are allowed to spend). Widgets only see `RenderQuality`.

## Facts

| Fact | Android | iOS |
|---|---|---|
| Total RAM | `device_info_plus` `AndroidDeviceInfo.physicalRamSize` (MB, from `MemoryInfo.totalMem`) | `IosDeviceInfo.physicalRamSize` (MB) |
| CPU cores | `Platform.numberOfProcessors` | same |
| OS level | `version.sdkInt` (< 29 → OpenGL ES backend) | `systemVersion` |
| Low-RAM device flag | `ActivityManager.isLowRamDevice()` via channel (true on Android Go) | n/a |
| Media performance class | `Build.VERSION.MEDIA_PERFORMANCE_CLASS` via channel (API 31+, 0 when undeclared; 30/31/33/34… = device meets that Android version's class) | n/a |
| Model | `model`, `hardware`, `board` (for a deny/allow list) | `utsname.machine` (e.g. `iPhone12,8`) |

**Pitfall:** `AndroidDeviceInfo.isLowRamDevice` in `device_info_plus` 13.x is filled from `ActivityManager.MemoryInfo.lowMemory`, which means "the system is low on memory right now", not `ActivityManager.isLowRamDevice()`. Use the channel below for the device class.

```yaml
dependencies:
  device_info_plus: ^13.3.0   # needs Flutter >= 3.38.1
  get_it: ^9.3.0
```

Android side (in `MainActivity.kt`; compiled against the 3.41 template). If the app already has a bridge layer, put it there (`add-to-app-native-bridges-skill`, if installed):

```kotlin
import android.app.ActivityManager
import android.content.Context
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app/device_class")
            .setMethodCallHandler { call, result ->
                if (call.method != "deviceClass") return@setMethodCallHandler result.notImplemented()
                val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                result.success(
                    mapOf(
                        "isLowRamDevice" to am.isLowRamDevice,
                        "memoryClassMb" to am.memoryClass,
                        "mediaPerformanceClass" to
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.VERSION.MEDIA_PERFORMANCE_CLASS else 0,
                    ),
                )
            }
    }
}
```

## Facts → tier → quality

The thresholds are starting points. Tune them with field data (frame metrics per model from `perf-dashboard-skill`), not intuition.

```dart
enum DeviceTier { low, mid, high }

class DeviceFacts {
  const DeviceFacts({
    required this.ramMb,
    required this.cores,
    this.androidSdk,
    this.isLowRamDevice = false,
    this.mediaPerformanceClass = 0,
  });
  final int ramMb;
  final int cores;
  final int? androidSdk;
  final bool isLowRamDevice;

  /// Build.VERSION.MEDIA_PERFORMANCE_CLASS (Android 12+), 0 when undeclared.
  final int mediaPerformanceClass;
}

DeviceTier classify(DeviceFacts f) {
  if (f.isLowRamDevice || f.ramMb < 3000 || f.cores <= 4) return DeviceTier.low;
  if (f.androidSdk != null && f.androidSdk! < 29) return DeviceTier.low; // GLES only
  if (f.mediaPerformanceClass >= 33 /* Android 13 */) return DeviceTier.high;
  if (f.ramMb < 6000) return DeviceTier.mid;
  return DeviceTier.high;
}

class DeviceTierProbe {
  DeviceTierProbe({DeviceInfoPlugin? info}) : _info = info ?? DeviceInfoPlugin();
  final DeviceInfoPlugin _info;
  static const _channel = MethodChannel('app/device_class');

  Future<DeviceFacts> read() async {
    final cores = Platform.numberOfProcessors;
    if (Platform.isAndroid) {
      final a = await _info.androidInfo;
      // device_info_plus' isLowRamDevice is MemoryInfo.lowMemory (pressure right
      // now), not ActivityManager.isLowRamDevice(); ask the platform directly.
      final native = await _channel.invokeMapMethod<String, Object?>('deviceClass') ?? const {};
      return DeviceFacts(
        ramMb: a.physicalRamSize,
        cores: cores,
        androidSdk: a.version.sdkInt,
        isLowRamDevice: native['isLowRamDevice'] as bool? ?? false,
        mediaPerformanceClass: native['mediaPerformanceClass'] as int? ?? 0,
      );
    }
    if (Platform.isIOS) {
      final i = await _info.iosInfo;
      return DeviceFacts(ramMb: i.physicalRamSize, cores: cores);
    }
    return DeviceFacts(ramMb: 8000, cores: cores);
  }
}
```

iOS: every ProMotion iPhone has ≥ 6 GB RAM, and 2–3 GB models (iPhone 8/X/SE 2nd gen class) are your iOS low tier. RAM is a better proxy than parsing `utsname.machine`. Keep a small model override list only for known outliers.

```dart
@immutable
class RenderQuality {
  const RenderQuality({
    required this.tier,
    required this.backdropBlur,
    required this.shadows,
    required this.parallax,
    required this.imageScale,
    required this.decorativeAnimations,
  });

  factory RenderQuality.forTier(DeviceTier tier) => switch (tier) {
        DeviceTier.low => RenderQuality(
            tier: tier,
            backdropBlur: false,
            shadows: false,
            parallax: false,
            imageScale: 0.75,
            decorativeAnimations: false,
          ),
        DeviceTier.mid => RenderQuality(
            tier: tier,
            backdropBlur: false,
            shadows: true,
            parallax: false,
            imageScale: 1,
            decorativeAnimations: true,
          ),
        DeviceTier.high => RenderQuality(
            tier: tier,
            backdropBlur: true,
            shadows: true,
            parallax: true,
            imageScale: 1,
            decorativeAnimations: true,
          ),
      };

  final DeviceTier tier;
  final bool backdropBlur;
  final bool shadows;
  final bool parallax;

  /// Multiplier on cacheWidth/cacheHeight (decode fewer pixels on low tier).
  final double imageScale;
  final bool decorativeAnimations;

  @override
  bool operator ==(Object other) => other is RenderQuality && other.tier == tier;
  @override
  int get hashCode => tier.hashCode;
}
```

## Wiring: get_it at bootstrap, InheritedWidget in the tree

```dart
/// Bootstrap: decide once, before runApp.
Future<void> registerRenderQuality() async {
  DeviceTier tier;
  try {
    tier = classify(await DeviceTierProbe().read());
  } on Object {
    tier = DeviceTier.mid; // never block startup on a probe
  }
  locator.registerSingleton<RenderQuality>(RenderQuality.forTier(tier));
}

/// Widgets read quality from context (testable, overridable per subtree).
class RenderQualityScope extends InheritedWidget {
  const RenderQualityScope({super.key, required this.quality, required super.child});
  final RenderQuality quality;

  static RenderQuality of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<RenderQualityScope>()?.quality ??
      RenderQuality.forTier(DeviceTier.mid);

  @override
  bool updateShouldNotify(RenderQualityScope old) => old.quality != quality;
}

class App extends StatelessWidget {
  const App({super.key, required this.home});
  final Widget home;
  @override
  Widget build(BuildContext context) => RenderQualityScope(
        quality: locator<RenderQuality>(),
        child: home, // in a real app: MaterialApp.router(...) goes here
      );
}
```

- Non-widget code (image URL builders choosing a CDN size, a repository choosing page size) reads `locator<RenderQuality>()`.
- Widgets read `RenderQualityScope.of(context)`, so a widget test or a golden can pin any tier.
- The probe stays out of `classify`, which keeps the thresholds unit-testable.
- Riverpod/provider projects expose the same `RenderQuality` as a provider instead of the `InheritedWidget`.

## Adaptive widgets

```dart
class Thumbnail extends StatelessWidget {
  const Thumbnail({super.key, required this.url, this.size = 96});
  final String url;
  final double size;
  @override
  Widget build(BuildContext context) {
    final q = RenderQualityScope.of(context);
    final px = (size * MediaQuery.devicePixelRatioOf(context) * q.imageScale).round();
    return Image.network(
      url,
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: px,
      filterQuality: q.tier == DeviceTier.low ? FilterQuality.low : FilterQuality.medium,
    );
  }
}
```

The same pattern applies elsewhere:

- `FrostedToolbar(blur: q.backdropBlur)` (SKILL.md),
- `BoxShadow`s only when `q.shadows`, otherwise a 1 px `outlineVariant` border or tonal surface,
- parallax `Transform` only when `q.parallax`,
- staggered entrances collapse to one fade when `!q.decorativeAnimations`.

Reduce-motion overrides all of these (`MediaQuery.disableAnimationsOf`).

## Runtime downgrade

Facts misjudge some devices: a thermally throttled flagship, or a cheap phone with a 120 Hz panel. Watch real frames once per session and persist a downgrade for the next launch:

```dart
class TierWatchdog {
  TierWatchdog({
    required this.current,
    required this.budget,
    required this.onDowngrade,
    this.sampleSize = 600, // ~10 s of animation at 60 Hz
  });

  final DeviceTier current;
  final Duration budget;
  final void Function(DeviceTier lower) onDowngrade;
  final int sampleSize;
  final _ui = <int>[];
  final _raster = <int>[];

  void start() => SchedulerBinding.instance.addTimingsCallback(_onTimings);
  void stop() => SchedulerBinding.instance.removeTimingsCallback(_onTimings);

  void _onTimings(List<FrameTiming> timings) {
    for (final t in timings) {
      _ui.add(t.buildDuration.inMicroseconds);
      _raster.add(t.rasterDuration.inMicroseconds);
    }
    if (_ui.length < sampleSize) return;
    stop();
    final limit = budget.inMicroseconds;
    if ((_p90(_ui) > limit || _p90(_raster) > limit) && current != DeviceTier.low) {
      onDowngrade(DeviceTier.values[current.index - 1]);
    }
  }

  static int _p90(List<int> v) => (v.toList()..sort())[(v.length * 0.9).floor()];
}
```

`FrameTiming`s only arrive for frames that were actually drawn, so idle time doesn't dilute the sample. Persist the downgraded tier (e.g. `SharedPreferencesAsync`) keyed by app version, and take the min of persisted and classified tier at startup. Don't switch quality mid-screen.

## Tests

```dart
test('classify', () {
  expect(classify(const DeviceFacts(ramMb: 2048, cores: 8)), DeviceTier.low);
  expect(classify(const DeviceFacts(ramMb: 4096, cores: 8, androidSdk: 33)), DeviceTier.mid);
  expect(
    classify(const DeviceFacts(ramMb: 8192, cores: 8, androidSdk: 34, mediaPerformanceClass: 34)),
    DeviceTier.high,
  );
  expect(classify(const DeviceFacts(ramMb: 6144, cores: 6, isLowRamDevice: true)), DeviceTier.low);
});

testWidgets('RenderQualityScope falls back to mid', (tester) async {
  late RenderQuality q;
  await tester.pumpWidget(Builder(builder: (c) {
    q = RenderQualityScope.of(c);
    return const SizedBox();
  }));
  expect(q.tier, DeviceTier.mid);
});
```

For widgets, wrap in `RenderQualityScope(quality: RenderQuality.forTier(DeviceTier.low), child: ...)` and assert the cheap path (`find.byType(BackdropFilter)` finds nothing, no `BoxShadow`).

## Device matrix

| Slot | Example class | Why |
|---|---|---|
| Android low | Android Go / ≤ 3 GB, Android 9–10, Mali/PowerVR | OpenGL ES backend, slow UI thread, low-RAM image eviction |
| Android mid | 4–6 GB, Adreno 6xx, 90 Hz | Vulkan or deny-listed fallback; 11 ms budget |
| Android high | Current flagship, 120 Hz | 8.3 ms budget exposes UI-thread work hidden at 60 Hz |
| iOS low | 2–3 GB, 60 Hz | Oldest supported iOS device |
| iOS high | ProMotion | 120 Hz budget |

Run the same `integration_test` scroll and transition scenarios on every slot in profile mode (Firebase Test Lab or a device farm for the Android spread), and record the backend line from logcat with each Android result.
