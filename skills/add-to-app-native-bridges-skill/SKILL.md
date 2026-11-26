---
name: add-to-app-native-bridges-skill
description: Flutter add-to-app integrations and native bridges (Flutter 3.41). Covers embedding a Flutter module in existing iOS and Android apps, engine prewarming, caching and FlutterEngineGroup, entrypoints and initial routes, native/Flutter navigation, UIScene; choosing MethodChannel vs Pigeon vs FFI vs native assets; Pigeon APIs, streams, typed errors and versioning; high-throughput channels (batching, binary codecs, TaskQueue, BackgroundIsolateBinaryMessenger, backpressure); FFI memory ownership and build hooks; and wrapping a native SDK behind a Dart repository with tests. Use when adding Flutter to a native app, designing a platform channel, Pigeon schema or FFI binding, wrapping an analytics/payment/camera SDK, or debugging slow native calls. Trigger on add-to-app, flutter module, FlutterEngine, FlutterEngineGroup, MethodChannel, EventChannel, Pigeon, @HostApi, ffigen, dart:ffi, @Native, NativeFinalizer, hook/build.dart, native assets.
---

# Add-to-app and native bridges

Read the project first: the host apps (Xcode project / Podfile / `Package.swift`, `settings.gradle(.kts)`, `Application`/`AppDelegate`/`SceneDelegate`), the module's `pubspec.yaml`, and any existing channels (`grep -rn "MethodChannel\|EventChannel\|BasicMessageChannel\|pigeon"`). **Extend what exists.** Don't migrate a working integration style unless that's the task.

## Version baseline (verified Nov 2026 on Flutter 3.41.9 / Dart 3.11.5)

```yaml
dependencies:
  go_router: ^17.5.0          # 18.x needs Flutter 3.44
  ffi: ^2.1.4                 # Arena, calloc, using()
dev_dependencies:
  pigeon: ^27.3.0             # highest that resolves in a Flutter 3.41 package (see below)
  mocktail: ^1.0.5
```

- **Pigeon 28+ cannot be a dev dependency of a Flutter 3.41 package.** Its `analyzer` needs `meta ^1.18`, and Flutter 3.41 pins `meta 1.17.0`. Either stay on 27.3 (callback-style async on Swift/Kotlin) or run Pigeon `>=30.0.2 <30.0.3` from a separate pure-Dart `tool/bridge_gen` package. That gives Swift `async throws` / Kotlin `suspend`. See references/pigeon.md. Pigeon 30.0.3+ needs Dart 3.12 / Flutter 3.44.
- **FFI package on 3.41:** `hooks ^2.0.2`, `code_assets ^1.2.1`, `native_toolchain_c ^0.19.2`, dev `ffigen ^21.0.0`. Newer `code_assets` 2.x and `ffigen` 22+ conflict with the same `meta` pin. Build hooks ship in Dart 3.10+ / Flutter 3.38+ with no experiment flag. The 3.41 `flutter` tool still prints "build hooks … currently in preview", so pin versions.
- **iOS integration on 3.41:** CocoaPods (`podhelper.rb`) or `flutter build ios-framework` xcframeworks. Add-to-app through Swift Package Manager (`flutter build swift-package`) arrives in **Flutter 3.44**, where SwiftPM becomes the default. The CocoaPods trunk goes read-only on **2 Dec 2026**: existing pods still install, but plan the SwiftPM move with the 3.44 upgrade.
- Minimums for hosts: Android `minSdk 24`, Java 17. iOS 13 (module template). Kotlin hosts using Pigeon 28+ also need `kotlinx-coroutines-android`.

## Pick the bridge

| Need | Use | Why |
|---|---|---|
| Typed request/response to a platform SDK (payments, analytics, auth, camera control) | **Pigeon** (`@HostApi`, `@async`) | Generated Swift/Kotlin/Dart. Compile errors instead of runtime `MissingPluginException`/cast errors. Same channel speed as MethodChannel |
| Native → Flutter calls (push, session expiry, "navigate to") | **Pigeon `@FlutterApi`** | Typed callbacks into Dart |
| Continuous native events (progress, sensor, connectivity) | **Pigeon `@EventChannelApi`** (Swift/Kotlin/Dart only) | Typed `Stream<T>`, sealed event classes |
| Raw bytes at high rate (audio/video frames, sensor batches, protobuf) | **`BasicMessageChannel<ByteData>` + `BinaryCodec`**, batched | No codec tree walk. One message per batch, not per sample |
| C/C++/Rust library, or CPU-heavy native code you own | **FFI** (`ffigen` + `@Native` + build hook) | Direct calls, no message hop, no serialization. You own memory and threading |
| Calling Java/Kotlin/Android SDK APIs directly from Dart | **jnigen 1.1** (`jni` 1.2 runtime) | Generated JNI bindings. Each Java object is a global ref: release in loops |
| Calling Obj-C / `@objc` Swift APIs directly from Dart | **ffigen** (Obj-C mode, `objective_c` package) | Plain Swift without `@objc`: `swiftgen` is experimental. Prefer Pigeon there |
| One-off, tiny, legacy | `MethodChannel` | Fine for 1–2 calls. Migrate to Pigeon once the surface grows |

Never JSON-encode over a channel (`jsonEncode` → `String` → `StandardMessageCodec`). It's the slowest option and untyped. Pigeon's native-interop mode (FFI/JNI under Pigeon, Pigeon 29+) is still **preview** and isn't available on 3.41 anyway.

**Sync vs async:** every channel/Pigeon call is async: one platform-thread hop each way, typically sub-millisecond, but with unbounded tail latency when the platform main thread is busy. FFI calls are synchronous on the calling isolate: great for microsecond functions, a frame drop for anything long (move it to `Isolate.run`).

## Rules

1. **One `FlutterEngine` per Flutter surface, prewarmed, owned by the host's app-level object** (`Application` / `AppDelegate` or an app-scoped DI container). Never let each screen spin up an implicit engine (`FlutterViewController(project:)`, `FlutterActivity.withNewEngine()`) for a frequently shown screen: that costs first-frame latency every time.
2. **Several Flutter surfaces at once → `FlutterEngineGroup`.** Spawned engines share the GPU context, fonts and isolate group snapshot, at about 180 kB extra each according to the Flutter docs. A single engine can drive **one** `FlutterViewController`/`FlutterActivity` at a time. Engines don't share Dart memory: they talk through the host (Pigeon) or shared storage.
3. **Register bridges per engine.** `GeneratedPluginRegistrant.register(with:)` (iOS) and your Pigeon `setUp(...)` run for every engine you create. A missing `setUp` shows up in Dart as `PlatformException(code: 'channel-error')`.
4. **Route with `initialRoute` + go_router; never hardcode `home:`.** The host passes `initialRoute` (or Dart entrypoint args). `GoRouter(initialLocation: null)` reads `PlatformDispatcher.defaultRouteName`. For a cached engine that's already running, navigate with a Pigeon `@FlutterApi` (`go(location)`): `setInitialRoute` after `runApp` has no effect.
5. **Leave Flutter through the host.** A Pigeon `HostNavigationApi.dismiss(result)` lets native pop or dismiss and receive the result. Don't rely on `SystemNavigator.pop()` inside an embedded screen.
6. **iOS hosts adopt UIScene with Flutter's delegates:** `AppDelegate: FlutterAppDelegate` (or `FlutterAppLifeCycleProvider`) and `SceneDelegate: FlutterSceneDelegate` (or `FlutterSceneLifeCycleProvider` with a `FlutterPluginSceneLifeCycleDelegate`). Since Flutter 3.41, UIScene is the default and plugins expect scene callbacks (`openURLContexts`, `continue userActivity`).
7. **Every bridge is versioned.** Put a `const int bridgeVersion = N;` in the Pigeon schema (Pigeon 27.3+ emits it to every language). The native side returns its compiled value from `nativeBridgeVersion()`, and Dart checks it at startup. Needed when the module ships as prebuilt AAR/xcframeworks on a different cadence than the host.
8. **Channels are a data-source detail.** Only one class per SDK imports the generated Pigeon file: a `XRepository` implementation (or data source) that maps generated types to domain models and `PlatformException` codes to a `sealed` failure type. Blocs, notifiers and widgets never see `PlatformException`, `MethodChannel` or generated classes.
9. **Error codes are part of the contract.** Native code throws `PigeonError(code:)` (Swift) or `FlutterError(code, …)` (Kotlin) with a documented, finite set of codes. Dart switches on `e.code`. Never parse `message`.
10. **Threads:** native → Flutter calls (FlutterApi, EventSink, `channel.send`) happen on the **platform main thread**. Hop back with `DispatchQueue.main.async` / `Handler(Looper.getMainLooper()).post`, because SDK callbacks often arrive on their own threads. Slow host handlers go on a **background TaskQueue** (`@TaskQueue(type: TaskQueueType.serialBackgroundThread)` in Pigeon, `makeBackgroundTaskQueue()` for raw channels), so they don't block the platform thread.
11. **Throughput:** batch (≥ 1 message per frame, not per item), send `Uint8List`/`Int64List`/`Float64List` instead of `List<num>`, and use `BinaryCodec` for raw streams. Event channels have **no backpressure**: coalesce or drop on the native side (latest-value, per-frame batch), or use an ack/credit protocol. Throttling in Dart doesn't reduce channel traffic.
12. **Off the UI isolate:** big payloads and slow calls can be made from a background isolate after `BackgroundIsolateBinaryMessenger.ensureInitialized(RootIsolateToken.instance!)`. Read the token on the root isolate and pass it in. Long FFI calls go into `Isolate.run`.
13. **FFI memory has exactly one owner.** Temporary buffers use `using((arena) { … })`. Long-lived native objects get a Dart owner class with `close()` **and** a `NativeFinalizer` as a leak safety net. Copy out of native memory before freeing it. See references/ffi.md.
14. **Generated code is committed and checked in CI.** Run `dart run pigeon --input pigeons/x.dart` (or `dart run tool/ffigen.dart`) in CI and fail on `git diff --exit-code`.
15. **Measure, don't guess.** Wrap bridge calls in `TimelineTask` and a `Stopwatch` in profile builds. Track p50/p95 per call, not averages.

## Add-to-app essentials

```bash
flutter create -t module --org com.example my_flutter   # .ios/.android are generated; don't edit or commit them
cd my_flutter && flutter build aar                      # Android: Maven repo in build/host/outputs/repo
flutter build ios-framework --output=../ios-host/Flutter   # iOS: Debug/Profile/Release xcframeworks
flutter attach                                          # hot reload into a running host (debug build)
```

| Host | Option | Use when |
|---|---|---|
| iOS | CocoaPods `install_all_flutter_pods` | Host already uses CocoaPods and every dev has the Flutter SDK. Rebuilds Dart automatically |
| iOS | Embedded `xcframeworks` (`ios-framework`, `--cocoapods` for a `Flutter.podspec`) | Host devs/CI without Flutter. Module built and versioned by the Flutter team. **Default on 3.41** for large orgs |
| iOS | SwiftPM (`flutter build swift-package`) | Flutter **3.44+** only. The future default |
| Android | AAR (`flutter build aar`) | Host builds without the Flutter SDK. Publish to an internal Maven repo with a version |
| Android | Source (`include_flutter.groovy` from `settings.gradle.kts`) | Same repo, one-click build, rapid iteration on both sides |

Full Podfile, framework embedding, Gradle snippets, UIScene delegates, `FlutterEngineGroup` code (Swift and Kotlin, both compile-checked), `flutter attach` and the iOS 26 LLDB init file: references/add-to-app.md.

### Dart side of a module

```dart
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

/// Default entrypoint: the host picks the screen with initialRoute.
void main() => runApp(ModuleApp(router: _router(initialLocation: null)));

/// Second entrypoint for a dedicated engine. `args` come from
/// `entrypointArgs` (iOS) / `setDartEntrypointArgs` (Android).
@pragma('vm:entry-point') // otherwise tree-shaken in release
void checkoutMain(List<String> args) => runApp(
  ModuleApp(router: _router(initialLocation: '/checkout/${args.first}')),
);

GoRouter _router({required String? initialLocation}) => GoRouter(
  // null → PlatformDispatcher.defaultRouteName, i.e. the host's initialRoute.
  // A non-'/' host route always wins over initialLocation.
  initialLocation: initialLocation,
  routes: [
    GoRoute(path: '/', builder: (_, _) => const Placeholder()),
    GoRoute(
      path: '/checkout/:orderId',
      builder: (_, state) =>
          CheckoutPage(orderId: state.pathParameters['orderId']!),
    ),
  ],
);
```

Dependency setup (get_it, AppConfig) runs inside each entrypoint before `runApp`. Each engine is a separate isolate with its own globals, so singletons are per engine.

## Pigeon in one screen

```dart
// pigeons/payments.dart  →  dart run pigeon --input pigeons/payments.dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(PigeonOptions(
  dartOut: 'lib/src/bridge/payments.g.dart',
  dartPackageName: 'my_flutter',
  kotlinOut: '../android-host/app/src/main/kotlin/com/example/host/bridge/Payments.g.kt',
  kotlinOptions: KotlinOptions(package: 'com.example.host.bridge'),
  swiftOut: '../ios-host/Host/Bridge/Payments.g.swift',
))
const int bridgeVersion = 3; // bump on every incompatible schema change

enum PaymentStatus { authorized, declined, cancelled }

class PaymentRequest {
  PaymentRequest({required this.amountMinor, required this.currency});
  int amountMinor;
  String currency;
  String? reference;
}

class PaymentResult {
  PaymentResult({required this.status, this.transactionId});
  PaymentStatus status;
  String? transactionId;
}

sealed class PaymentEvent {}
class SheetPresented extends PaymentEvent {}
class ProgressChanged extends PaymentEvent {
  ProgressChanged({required this.fraction});
  double fraction;
}

@HostApi()
abstract class PaymentsHostApi {
  int nativeBridgeVersion();
  @async
  PaymentResult pay(PaymentRequest request);
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Uint8List encryptReceipt(Uint8List plain);
}

@FlutterApi()
abstract class PaymentsFlutterApi {
  void onSessionExpired(String reason);
}

@EventChannelApi()
abstract class PaymentsEventApi {
  PaymentEvent paymentEvents(); // generated Dart: top-level Stream<PaymentEvent> paymentEvents()
}
```

Generated Dart: `PaymentsHostApi` is a concrete class (mock it with mocktail), `PaymentsFlutterApi.setUp(impl)` registers the Dart handler, and `paymentEvents()` returns a broadcast stream that creates a **new EventChannel per call**, so call it once. Native implementations, error mapping, events, versioning, multiple engines and tests: references/pigeon.md.

## The repository boundary

```dart
/// What blocs depend on. No channels, no generated types.
abstract interface class PaymentsRepository {
  Future<void> ensureCompatible();
  Future<Receipt> pay({required int amountMinor, required String currency});
  Stream<CheckoutProgress> get progress;
}

final class PigeonPaymentsRepository implements PaymentsRepository {
  PigeonPaymentsRepository({bridge.PaymentsHostApi? hostApi, Stream<bridge.PaymentEvent>? events})
    : _hostApi = hostApi ?? bridge.PaymentsHostApi(),
      _events = events ?? bridge.paymentEvents(); // created once

  final bridge.PaymentsHostApi _hostApi;
  final Stream<bridge.PaymentEvent> _events;

  @override
  Future<void> ensureCompatible() async {
    final native = await _guard(_hostApi.nativeBridgeVersion);
    if (native != bridge.bridgeVersion) {
      throw BridgeVersionMismatch(dart: bridge.bridgeVersion, native: native);
    }
  }

  // pay() and progress map generated types to domain types, all inside _guard.

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      throw switch (e.code) {
        'declined' => PaymentDeclined(e.message ?? 'declined'),
        'cancelled' => const PaymentCancelled(),
        // channel-error = no handler: setUp missing on this engine.
        'sdk-unavailable' || 'channel-error' => PaymentSdkUnavailable(e.message ?? e.code),
        _ => UnknownPaymentFailure('${e.code}: ${e.message}'),
      };
    }
  }
}
```

`PaymentFailure` is a `sealed class … implements Exception` with one subclass per code. Register `PaymentsRepository` in the locator as `PigeonPaymentsRepository`. In tests, inject a mock `PaymentsHostApi` and a `StreamController`'s stream. With bloc, the bloc gets the repository by constructor (see bloc-skill if installed). A streaming SDK exposed as shared state fits rxdart-repository-skill.

## High-throughput channel (raw bytes, batched)

```dart
class SampleChannel {
  SampleChannel({BinaryMessenger? messenger})
    : _channel = BasicMessageChannel<ByteData>('app/frames', const BinaryCodec(),
          binaryMessenger: messenger);

  final BasicMessageChannel<ByteData> _channel;
  final _pending = <double>[];
  Timer? _flush;

  void add(double sample) {
    _pending.add(sample);
    if (_pending.length >= 512) {
      _send();
    } else {
      _flush ??= Timer(const Duration(milliseconds: 16), _send); // ≤ 1 message per frame
    }
  }

  void _send() {
    _flush?.cancel();
    _flush = null;
    if (_pending.isEmpty) return;
    // [count:int32][pad:int32][count × float64]: the pad keeps the doubles 8-byte aligned.
    final bytes = ByteData(8 + _pending.length * 8)..setInt32(0, _pending.length, Endian.little);
    for (var i = 0; i < _pending.length; i++) {
      bytes.setFloat64(8 + i * 8, _pending[i], Endian.little);
    }
    _pending.clear();
    unawaited(_channel.send(bytes));
  }
}

/// Large payload from a background isolate: the UI isolate never encodes it.
Future<Uint8List> encryptInBackground(Uint8List plain) {
  final token = RootIsolateToken.instance!; // read on the root isolate
  return Isolate.run(() async {
    BackgroundIsolateBinaryMessenger.ensureInitialized(token);
    return bridge.PaymentsHostApi().encryptReceipt(plain); // uses this isolate's messenger
  });
}
```

Native receivers use `FlutterBinaryCodec` / `BinaryCodec.INSTANCE_DIRECT` on a background task queue (references/pigeon.md → Raw channels). On the Dart receive side, a `ByteData` from the engine is valid only inside the handler: copy what you keep.

## Testing

- **Repository unit tests:** `class _MockHostApi extends Mock implements bridge.PaymentsHostApi {}`, plus `registerFallbackValue(PaymentRequest(...))`. Assert the domain mapping and each error code → failure type.
- **Contract tests:** `TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMessageHandler('dev.flutter.pigeon.<pkg>.PaymentsHostApi.pay', …)`, replying with `PaymentsHostApi.pigeonChannelCodec.encodeMessage([...])`. `[value]` is success, `[code, message, details]` is an error. No handler gives `channel-error`.
- **Raw channels:** the same mock handler, assert batch sizes and byte layout.
- **Native side:** unit-test the Swift/Kotlin implementation of the generated protocol/interface directly (XCTest / Swift Testing, JUnit) with a fake SDK. It's a plain class.
- **FFI:** `dart test` in the FFI package runs the build hook and calls the real C code.
- **End to end:** one `integration_test` per host flow, run inside the module's generated host apps (`.ios`/`.android`) or a test harness app.

## Upgrading to Flutter 3.44+

- Pigeon moves to 30.x in the Flutter package. `@async` host methods and all `@FlutterApi` methods become Swift `async throws` / Kotlin `suspend` (use `@asyncCallback` to keep callbacks). Event channel `register` returns a handle for unregistering.
- iOS: migrate to `flutter build swift-package` + `flutter_integration.sh`. Remove `podhelper.rb` lines or the embedded xcframeworks.
- go_router 18, `code_assets`/`ffigen` 23 (its YAML config is deprecated; the Dart `FfiGenerator` API is the way forward).

## Review checklist

- A screen creates an implicit engine (`withNewEngine()`, `FlutterViewController(project:)`) for something shown often.
- One engine attached to two view controllers/activities, or engines never destroyed.
- Pigeon `setUp`/`GeneratedPluginRegistrant` missing for an engine from `FlutterEngineGroup`.
- `jsonEncode` over a channel, or `List<int>`/`List<double>` instead of typed data for big arrays.
- One channel message per item in a high-rate loop. No batching, no coalescing on the native side.
- `EventSink`/FlutterApi called off the main thread, or slow handlers without a TaskQueue.
- `PlatformException` or generated types visible in blocs, widgets or domain code. Errors mapped by parsing `message`.
- No bridge version check between prebuilt module artifacts and the host.
- FFI: `malloc` without a matching free, pointers kept after `using` returns, long synchronous FFI calls on the UI isolate, no `close()` on native-object wrappers.
- Generated code edited by hand or out of date.

## Related skills (optional)

performance-skill (profiling the UI isolate), rendering-frame-budget-skill (frame budget when native work competes with rendering), perf-dashboard-skill (tracking bridge latency over releases), bloc-skill / rxdart-repository-skill (consuming the repository), flavors-config-skill (per-flavor host builds), observability-skill (reporting bridge failures).
