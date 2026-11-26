# Energy, thermal and battery (native, via Pigeon)

Neither platform exposes "joules used by my app" at runtime. What you can collect:

| Signal | iOS | Android |
|---|---|---|
| Thermal state, live | `ProcessInfo.thermalState` + `thermalStateDidChangeNotification` | `PowerManager.currentThermalStatus` + `addThermalStatusListener` (API 29+) |
| Battery level, charging | `UIDevice.batteryLevel`/`batteryState` (enable monitoring first) | `BatteryManager.BATTERY_PROPERTY_CAPACITY`, `isCharging` |
| Low-power mode | `ProcessInfo.isLowPowerModeEnabled` | `PowerManager.isPowerSaveMode` |
| Energy drivers per day | **MetricKit** `MXMetricPayload`: CPU/GPU time, display APL, location time, network bytes, foreground/background time | none at runtime. Android vitals (Play Console): excessive wake locks, background Wi-Fi scans, excessive wakeups |
| Abnormal exits | `MXAppExitMetric` counts in the same payload | `ActivityManager.getHistoricalProcessExitReasons` → `ApplicationExitInfo` (API 30+) |
| Aggregate truth | Xcode Organizer → Energy, Launches, Hangs | Play Console → Android vitals |

Battery % sampled from inside the app is device-wide and noisy, so use it as context (overlay, tag) and never as an app energy metric. Battery-drain regressions show up as rising **CPU time per foreground hour** (MetricKit) and as vitals warnings.

The native code below was checked like this: the Swift files type-check with `xcrun -sdk iphoneos swiftc -typecheck -target arm64-apple-ios15.0` against Flutter 3.41.9's `Flutter.xcframework`, and the Kotlin files compile in `flutter build apk` (minSdk 24, the Flutter 3.41 default). They haven't been run on a device: MetricKit payloads only arrive on real devices, about once a day. In Xcode you can force one with **Debug → Simulate MetricKit Payloads**.

## Pigeon schema

```dart
// pigeons/device_health.dart  (input only, not compiled into the app)
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(PigeonOptions(
  dartOut: 'lib/perf/native/device_health.g.dart',
  swiftOut: 'ios/Runner/DeviceHealth.g.swift',
  kotlinOut: 'android/app/src/main/kotlin/com/example/perf_demo/DeviceHealth.g.kt',
  kotlinOptions: KotlinOptions(package: 'com.example.perf_demo'),
))
/// Normalized across platforms. Android PowerManager THERMAL_STATUS_* and
/// iOS ProcessInfo.ThermalState both map onto these.
enum ThermalLevel { nominal, fair, serious, critical, unknown }

class DeviceHealth {
  DeviceHealth({
    required this.thermal,
    required this.batteryPercent,
    required this.charging,
    required this.lowPowerMode,
    required this.millisSinceProcessStart,
  });
  ThermalLevel thermal;
  int batteryPercent; // -1 if unknown
  bool charging;
  bool lowPowerMode; // iOS Low Power Mode / Android battery saver
  int millisSinceProcessStart;
}

/// One day of iOS MetricKit data, or one Android exit record. Values are already
/// converted to plain units so Dart doesn't need to know either framework.
class EnergyReport {
  EnergyReport({
    required this.periodStartMillis,
    required this.periodEndMillis,
    required this.appVersion,
    required this.values,
  });
  int periodStartMillis;
  int periodEndMillis;
  String appVersion;
  // e.g. cpu_time_s, gpu_time_s, foreground_s, background_s, cell_down_kb,
  // wifi_down_kb, location_s, display_apl, peak_memory_mb, scroll_hitch_ratio
  Map<String, double> values;
}

class ExitRecord {
  ExitRecord({required this.timestampMillis, required this.reason, required this.detail});
  int timestampMillis;
  String reason; // anr, low_memory, excessive_resource_usage, crash_native, ...
  String detail;
}

@HostApi()
abstract class DeviceHealthApi {
  DeviceHealth snapshot();

  /// MetricKit payloads received since the last call (iOS). Empty on Android.
  List<EnergyReport> takeEnergyReports();

  /// Abnormal exits since the last call (Android ApplicationExitInfo, API 30+). Empty on iOS.
  List<ExitRecord> takeExitRecords();
}

@FlutterApi()
abstract class DeviceHealthEvents {
  void onThermalChanged(ThermalLevel level);
}
```

```bash
dart run pigeon --input pigeons/device_health.dart
```

- Use pigeon **27.3.0** on Flutter 3.41 (later versions need a newer `meta`/SDK). Commit the generated files.
- Pigeon rejects a field named `description` (it clashes with Swift's `CustomStringConvertible`), hence `detail`.
- Pull (`take*`) instead of push for MetricKit and exits: payloads can arrive before the Dart side is listening. The native side buffers them and Dart drains the buffer after the first frame. Thermal changes are pushed (`@FlutterApi`) because they matter right away.

## iOS host (Swift)

```swift
// ios/Runner/DeviceHealthHost.swift
import Flutter
import MetricKit
import UIKit

/// Pigeon host for DeviceHealthApi + MetricKit subscriber. Register it at launch:
/// MetricKit delivers the previous day's payload shortly after app start.
final class DeviceHealthHost: NSObject, DeviceHealthApi, MXMetricManagerSubscriber {
  static let shared = DeviceHealthHost()

  private var events: DeviceHealthEvents?
  private let lock = NSLock()
  private var pendingReports: [EnergyReport] = []

  /// Call from didFinishLaunching, before the engine exists, so no payload is missed.
  func startMetricKit() {
    MXMetricManager.shared.add(self)
    UIDevice.current.isBatteryMonitoringEnabled = true
  }

  /// Call from didInitializeImplicitFlutterEngine.
  func attach(to messenger: FlutterBinaryMessenger) {
    DeviceHealthApiSetup.setUp(binaryMessenger: messenger, api: self)
    events = DeviceHealthEvents(binaryMessenger: messenger)
    NotificationCenter.default.addObserver(
      self, selector: #selector(thermalChanged),
      name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
  }

  // MARK: DeviceHealthApi

  func snapshot() throws -> DeviceHealth {
    let device = UIDevice.current
    let level = device.batteryLevel  // -1.0 when monitoring is off or unknown
    return DeviceHealth(
      thermal: Self.map(ProcessInfo.processInfo.thermalState),
      batteryPercent: level < 0 ? -1 : Int64((level * 100).rounded()),
      charging: device.batteryState == .charging || device.batteryState == .full,
      lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
      millisSinceProcessStart: Self.millisSinceProcessStart())
  }

  func takeEnergyReports() throws -> [EnergyReport] {
    lock.lock(); defer { lock.unlock() }
    let reports = pendingReports
    pendingReports.removeAll()
    return reports
  }

  func takeExitRecords() throws -> [ExitRecord] { [] }  // iOS exits: MXAppExitMetric below

  // MARK: MXMetricManagerSubscriber

  func didReceive(_ payloads: [MXMetricPayload]) {
    let reports = payloads.map(Self.report(from:))
    lock.lock(); pendingReports.append(contentsOf: reports); lock.unlock()
  }

  private static func report(from p: MXMetricPayload) -> EnergyReport {
    var v: [String: Double] = [:]
    // Energy drivers: Apple has no per-app joules API; CPU, GPU, display, location,
    // network and background time are what the Organizer's energy view is built from.
    if let cpu = p.cpuMetrics {
      v["cpu_time_s"] = cpu.cumulativeCPUTime.converted(to: .seconds).value
    }
    if let gpu = p.gpuMetrics {
      v["gpu_time_s"] = gpu.cumulativeGPUTime.converted(to: .seconds).value
    }
    if let display = p.displayMetrics?.averagePixelLuminance {
      v["display_apl"] = display.averageMeasurement.value  // average pixel luminance
    }
    if let loc = p.locationActivityMetrics {
      v["location_best_s"] = loc.cumulativeBestAccuracyTime.converted(to: .seconds).value
      v["location_100m_s"] = loc.cumulativeHundredMetersAccuracyTime.converted(to: .seconds).value
    }
    if let net = p.networkTransferMetrics {
      v["cell_down_kb"] = net.cumulativeCellularDownload.converted(to: .kilobytes).value
      v["cell_up_kb"] = net.cumulativeCellularUpload.converted(to: .kilobytes).value
      v["wifi_down_kb"] = net.cumulativeWifiDownload.converted(to: .kilobytes).value
    }
    if let time = p.applicationTimeMetrics {
      v["foreground_s"] = time.cumulativeForegroundTime.converted(to: .seconds).value
      v["background_s"] = time.cumulativeBackgroundTime.converted(to: .seconds).value
      v["bg_location_s"] = time.cumulativeBackgroundLocationTime.converted(to: .seconds).value
    }
    if let mem = p.memoryMetrics {
      v["peak_memory_mb"] = mem.peakMemoryUsage.converted(to: .megabytes).value
    }
    if let anim = p.animationMetrics {  // iOS 14+
      v["scroll_hitch_ratio"] = anim.scrollHitchTimeRatio.value  // ms of hitch per s of scroll
    }
    if let exits = p.applicationExitMetrics?.foregroundExitData {
      v["fg_exit_memory_limit"] = Double(exits.cumulativeMemoryResourceLimitExitCount)
      v["fg_exit_watchdog"] = Double(exits.cumulativeAppWatchdogExitCount)
      v["fg_exit_abnormal"] = Double(exits.cumulativeAbnormalExitCount)
    }
    if let bg = p.applicationExitMetrics?.backgroundExitData {
      v["bg_exit_cpu_limit"] = Double(bg.cumulativeCPUResourceLimitExitCount)
      v["bg_exit_memory_pressure"] = Double(bg.cumulativeMemoryPressureExitCount)
    }
    return EnergyReport(
      periodStartMillis: Int64(p.timeStampBegin.timeIntervalSince1970 * 1000),
      periodEndMillis: Int64(p.timeStampEnd.timeIntervalSince1970 * 1000),
      appVersion: p.latestApplicationVersion,
      values: v)
  }

  // MARK: Thermal

  @objc private func thermalChanged() {
    let level = Self.map(ProcessInfo.processInfo.thermalState)
    DispatchQueue.main.async {  // Pigeon FlutterApi calls must run on the platform thread
      self.events?.onThermalChanged(level: level) { _ in }
    }
  }

  private static func map(_ state: ProcessInfo.ThermalState) -> ThermalLevel {
    switch state {
    case .nominal: return .nominal
    case .fair: return .fair
    case .serious: return .serious
    case .critical: return .critical
    @unknown default: return .unknown
    }
  }

  private static func millisSinceProcessStart() -> Int64 {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0 else { return -1 }
    let start = info.kp_proc.p_starttime
    let startMs = Double(start.tv_sec) * 1000 + Double(start.tv_usec) / 1000
    return Int64(Date().timeIntervalSince1970 * 1000 - startMs)
  }
}
```

```swift
// ios/Runner/AppDelegate.swift (Flutter 3.41 UIScene template)
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    DeviceHealthHost.shared.startMetricKit()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    DeviceHealthHost.shared.attach(to: engineBridge.applicationRegistrar.messenger())
  }
}
```

- **Subscribe in `didFinishLaunching`.** MetricKit delivers yesterday's payload shortly after launch. A subscriber added later (e.g. from Dart) can miss it. `MXMetricManager.shared.pastPayloads` can recover recent ones if you persist what you've already reported.
- The pending buffer here lives in memory. If the app is killed before Dart drains it, that payload is lost. Persist it to a file if daily completeness matters.
- MetricKit fields used here: `cpuMetrics.cumulativeCPUTime`, `gpuMetrics.cumulativeGPUTime`, `displayMetrics.averagePixelLuminance`, `locationActivityMetrics.cumulative*AccuracyTime`, `networkTransferMetrics.cumulative{Cellular,Wifi}{Download,Upload}`, `applicationTimeMetrics.cumulative{Foreground,Background,BackgroundLocation}Time`, `memoryMetrics.peakMemoryUsage`, `animationMetrics.scrollHitchTimeRatio`, `applicationExitMetrics.{foreground,background}ExitData`.
- `MXDiagnosticPayload` (hang, CPU exception and crash diagnostics with call stacks) goes through the same subscriber (`didReceive(_ payloads: [MXDiagnosticPayload])`). Sentry's Cocoa SDK can also ingest MetricKit diagnostics (its `enableMetricKit` option on the native side). Don't report them twice.
- With the older non-UIScene template, call `attach(to:)` from `application(_:didFinishLaunchingWithOptions:)` with `(window.rootViewController as! FlutterViewController).binaryMessenger`.

## Android host (Kotlin)

```kotlin
// android/app/src/main/kotlin/<package>/DeviceHealthHost.kt
package com.example.perf_demo

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.BatteryManager
import android.os.Build
import android.os.PowerManager
import android.os.Process
import android.os.SystemClock
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.BinaryMessenger

class DeviceHealthHost(private val context: Context, messenger: BinaryMessenger) : DeviceHealthApi {
  private val power = context.getSystemService(PowerManager::class.java)
  private val battery = context.getSystemService(BatteryManager::class.java)
  private val events = DeviceHealthEvents(messenger)
  private val prefs = context.getSharedPreferences("device_health", Context.MODE_PRIVATE)

  // Called on the main executor, so the FlutterApi call is on the platform thread.
  private val thermalListener = PowerManager.OnThermalStatusChangedListener { status ->
    events.onThermalChanged(map(status)) {}
  }

  fun start() {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      power.addThermalStatusListener(ContextCompat.getMainExecutor(context), thermalListener)
    }
  }

  fun stop() {
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
      power.removeThermalStatusListener(thermalListener)
    }
  }

  override fun snapshot(): DeviceHealth = DeviceHealth(
    thermal = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) map(power.currentThermalStatus) else ThermalLevel.UNKNOWN,
    batteryPercent = battery.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY).toLong(),
    charging = battery.isCharging,
    lowPowerMode = power.isPowerSaveMode,
    millisSinceProcessStart = SystemClock.elapsedRealtime() - Process.getStartElapsedRealtime(),
  )

  override fun takeEnergyReports(): List<EnergyReport> = emptyList() // no per-app energy API on Android

  /** Exits of previous processes we haven't reported yet (API 30+). */
  override fun takeExitRecords(): List<ExitRecord> {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return emptyList()
    val am = context.getSystemService(ActivityManager::class.java)
    val lastSeen = prefs.getLong("last_exit_ts", 0L)
    val infos = am.getHistoricalProcessExitReasons(context.packageName, 0, 10)
      .filter { it.timestamp > lastSeen }
    infos.maxOfOrNull { it.timestamp }?.let { prefs.edit().putLong("last_exit_ts", it).apply() }
    return infos
      .filter { it.reason != ApplicationExitInfo.REASON_USER_REQUESTED && it.reason != ApplicationExitInfo.REASON_EXIT_SELF }
      .map { ExitRecord(it.timestamp, reasonName(it.reason), it.description ?: "") }
  }

  private fun map(status: Int): ThermalLevel = when (status) {
    PowerManager.THERMAL_STATUS_NONE -> ThermalLevel.NOMINAL
    PowerManager.THERMAL_STATUS_LIGHT, PowerManager.THERMAL_STATUS_MODERATE -> ThermalLevel.FAIR
    PowerManager.THERMAL_STATUS_SEVERE -> ThermalLevel.SERIOUS
    PowerManager.THERMAL_STATUS_CRITICAL, PowerManager.THERMAL_STATUS_EMERGENCY,
    PowerManager.THERMAL_STATUS_SHUTDOWN -> ThermalLevel.CRITICAL
    else -> ThermalLevel.UNKNOWN
  }

  private fun reasonName(reason: Int): String = when (reason) {
    ApplicationExitInfo.REASON_ANR -> "anr"
    ApplicationExitInfo.REASON_LOW_MEMORY -> "low_memory"
    ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "excessive_resource_usage"
    ApplicationExitInfo.REASON_CRASH -> "crash"
    ApplicationExitInfo.REASON_CRASH_NATIVE -> "crash_native"
    ApplicationExitInfo.REASON_FREEZER -> "freezer"
    else -> "other_$reason"
  }
}
```

```kotlin
// MainActivity.kt
package com.example.perf_demo

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {
  private var deviceHealth: DeviceHealthHost? = null

  override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
    super.configureFlutterEngine(flutterEngine)
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    deviceHealth = DeviceHealthHost(applicationContext, messenger).also {
      DeviceHealthApi.setUp(messenger, it)
      it.start()
    }
  }

  override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
    deviceHealth?.stop()
    DeviceHealthApi.setUp(flutterEngine.dartExecutor.binaryMessenger, null)
    deviceHealth = null
    super.cleanUpFlutterEngine(flutterEngine)
  }
}
```

- Thermal statuses map NONE → nominal, LIGHT/MODERATE → fair, SEVERE → serious, CRITICAL/EMERGENCY/SHUTDOWN → critical. From SEVERE upwards the system throttles CPU/GPU, so expect jank no matter what your code does. `getThermalHeadroom(forecastSeconds)` (API 30+) predicts throttling if you want to shed work early (pause prefetch, lower animation density).
- `getHistoricalProcessExitReasons` returns past processes of this app, newest first. The last-seen timestamp in SharedPreferences prevents reporting the same exit twice. `REASON_USER_REQUESTED`/`REASON_EXIT_SELF` are normal and filtered out. `REASON_LOW_MEMORY` and `REASON_EXCESSIVE_RESOURCE_USAGE` are the performance-relevant ones. ANRs also carry a trace (`getTraceInputStream()`) if you want to attach it.
- `Process.getStartElapsedRealtime()` (API 24) gives the true process start for a startup breakdown that includes the time before `main()`.
- **Android vitals** thresholds (Play Console) to watch next to your own data: cold start ≥ 5 s, warm ≥ 2 s, hot ≥ 1.5 s count as slow; user-perceived ANR rate and crash rate have "bad behavior" thresholds that affect store visibility; excessive partial wake locks are an energy flag.

## Dart side

```dart
// app/perf/device_health_service.dart
final class DeviceHealthService implements DeviceHealthEvents {
  DeviceHealthService({DeviceHealthApi? api, required PerfMetrics metrics})
      : _api = api ?? DeviceHealthApi(),
        _metrics = metrics;

  final DeviceHealthApi _api;
  final PerfMetrics _metrics;
  ThermalLevel thermal = ThermalLevel.unknown;

  Future<void> start() async {
    DeviceHealthEvents.setUp(this);
    thermal = (await _api.snapshot()).thermal;
    _metrics.setGlobalTag('thermal_at_start', thermal.name);
    await flushNativeReports();
  }

  Future<DeviceHealth> snapshot() => _api.snapshot();

  @override
  void onThermalChanged(ThermalLevel level) {
    thermal = level;
    _metrics.setGlobalTag('thermal', level.name); // every later span carries it
  }

  /// MetricKit (daily) and ApplicationExitInfo (per launch) -> one short span each.
  /// The span's own duration is meaningless; the values are the payload.
  Future<void> flushNativeReports() async {
    for (final r in await _api.takeEnergyReports()) {
      final span = _metrics.startSpan('energy.daily', 'app.energy', tags: {'payload_version': r.appVersion});
      span.setMeasurement('period_h', (r.periodEndMillis - r.periodStartMillis) / 3.6e6);
      r.values.forEach((k, v) => span.setMeasurement(k, v));
      await span.finish();
    }
    for (final e in await _api.takeExitRecords()) {
      final span = _metrics.startSpan('app.exit', 'app.exit', tags: {'reason': e.reason});
      span.setMeasurement('age_h', DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(e.timestampMillis)).inMinutes / 60);
      await span.finish(ok: false);
    }
  }
}
```

- `start()` runs after the first frame (bootstrap). It registers the thermal listener, tags the session with `thermal_at_start`, and drains pending MetricKit payloads and exits.
- `energy.daily` spans are always sampled (`tracesSampler` returns 1.0 for `app.energy`). Their duration is meaningless: chart the measurements by release, e.g. `cpu_time_s / foreground_s` (CPU seconds per foreground second) and `cell_down_kb / foreground_s`.
- In tests, pass a mocktail `DeviceHealthApi` to `DeviceHealthService(api: ...)`. Pigeon host APIs are plain classes with a default constructor.

## Acting on it

| Signal | Typical cause in a Flutter app | Fix |
|---|---|---|
| CPU time per foreground hour up | a `Timer.periodic`/stream polling, an animation running off-screen (`TickerMode`), repeated JSON parsing | stop timers in `AppLifecycleListener.onHide`, dispose controllers, cache parsed data |
| GPU time up | continuous animations, blur/shadows in lists, 120 Hz full-screen effects | `RepaintBoundary`, static shadows, pause animations when not visible |
| Display APL high | bright full-screen white UI on OLED | dark theme support (theming-skill) |
| Background time / bg exits up | background fetch or audio left on, location in background | stop work on pause, use platform schedulers |
| Cellular bytes up | images not cached or not resized, refetching page 1 every visit | HTTP cache headers, cache-then-network, `cacheWidth` |
| `thermal` ≥ serious correlates with jank | heavy work during scroll, camera/AR | defer non-visible work, degrade effects when hot |
