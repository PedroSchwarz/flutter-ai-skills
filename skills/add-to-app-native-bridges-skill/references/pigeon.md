# Pigeon bridges

Verified Nov 2026. The schema in SKILL.md was generated with Pigeon 27.3.0 and 30.0.2. The generated Swift plus the host code below type-check against Flutter 3.41.9's `Flutter.xcframework`. The generated Kotlin (27.3) plus the host code compile in a Flutter 3.41 Android build. Dart tests pass with `flutter test`.

## Generating

**In the Flutter package (Pigeon 27.3, the default on Flutter 3.41):**

```bash
flutter pub add dev:pigeon:^27.3.0
dart run pigeon --input pigeons/payments.dart
```

**Modern async signatures on Flutter 3.41 (Pigeon 30.0.2 from a tool package):** Pigeon 28+ can't resolve next to Flutter 3.41 (its `analyzer` needs `meta ^1.18`; Flutter pins 1.17.0). A pure-Dart package has no such pin:

```yaml
# my_flutter/tool/bridge_gen/pubspec.yaml
name: bridge_gen
publish_to: none
environment:
  sdk: ^3.11.0
dev_dependencies:
  pigeon: ">=30.0.2 <30.0.3"   # 30.0.3+ requires Dart 3.12
```

```bash
cd tool/bridge_gen && dart pub get && dart run pigeon --input pigeons/payments.dart
```

- Keep the schema inside `tool/bridge_gen/pigeons/` and point the outputs back with relative paths (`dartOut: '../../lib/src/bridge/payments.g.dart'`). Add `tool/**` to the module's `analyzer: exclude:` so it doesn't analyze a file importing a package it doesn't depend on.
- The generated Dart imports `package:meta`: add `meta: any` to the module's dependencies (Flutter's pinned version satisfies it).
- Kotlin output uses coroutines: the host needs `implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:<version>")`.

**Where outputs go in add-to-app:** the Swift/Kotlin files implement your host app's SDK wrappers, so write them into the **host** sources (`swiftOut: '../ios-host/Host/Bridge/Payments.g.swift'`). They `import Flutter` / `io.flutter.plugin.common.*`, which the host has through the module integration. If several host apps share the bridge, generate into a local Flutter plugin package in the monorepo instead. It's then registered by `GeneratedPluginRegistrant` and builds with the module.

**CI:** regenerate and fail on drift: `dart run pigeon --input pigeons/payments.dart && git diff --exit-code`.

## Schema features (what each generator supports)

| Feature | Notes |
|---|---|
| Data classes, enums, nullable fields, `List`/`Map` with type args | Plain enums only (no enhanced enums). Empty data classes since 27.2 |
| `sealed class` + subclasses | Becomes a Swift protocol, a Kotlin `sealed class` and a Dart `sealed class`: exhaustive `switch` in Dart |
| `Uint8List`, `Int32List`, `Int64List`, `Float64List` | Sent as typed data. **`Float32List` is not supported.** Swift sees `FlutterStandardTypedData`, Kotlin `ByteArray`/`IntArray`/`LongArray`/`DoubleArray` |
| `const int bridgeVersion = 3;` | Top-level constants are emitted to every language (27.3+) |
| `@HostApi()` | Dart → native. Methods are sync on native unless `@async` |
| `@async` | Native completes later. 27.x: Swift `completion: @escaping (Result<T, Error>) -> Void`, Kotlin `callback: (Result<T>) -> Unit`. 28+: Swift `async throws`, Kotlin `suspend` (`@asyncCallback` keeps the callback style) |
| `@TaskQueue(type: TaskQueueType.serialBackgroundThread)` | That host method's handler runs on a background serial queue (`makeBackgroundTaskQueue`). Not supported with Pigeon's native-interop mode |
| `@FlutterApi()` | Native → Dart. Native calls must be on the main thread. 28+: Swift `@MainActor async throws` |
| `@EventChannelApi()` | Native → Dart stream. **Swift, Kotlin and Dart generators only** |
| `@SwiftFunction('…')`, `@ObjCSelector('…')`, `@SwiftClass()` | Naming, or a Swift class instead of a struct |
| `@ProxyApi()` | Wraps native classes 1:1 as Dart proxies (instance managers). For big plugin surfaces such as webview/camera. Overkill for app bridges |

## Generated signatures (27.3, the SKILL.md schema)

```swift
protocol PaymentsHostApi {
  func nativeBridgeVersion() throws -> Int64
  func pay(request: PaymentRequest, completion: @escaping (Result<PaymentResult, Error>) -> Void)
  func encryptReceipt(plain: FlutterStandardTypedData) throws -> FlutterStandardTypedData
}
class PaymentsHostApiSetup { static func setUp(binaryMessenger:api:messageChannelSuffix:) }
class PaymentsFlutterApi { init(binaryMessenger:messageChannelSuffix:); func onSessionExpired(reason:completion:) }
class PaymentEventsStreamHandler: PigeonEventChannelWrapper<PaymentEvent> { static func register(with:instanceName:streamHandler:) }
final class PigeonError: Error { init(code: String, message: String?, details: Sendable?) }
```

```kotlin
interface PaymentsHostApi {
  fun nativeBridgeVersion(): Long
  fun pay(request: PaymentRequest, callback: (Result<PaymentResult>) -> Unit)
  fun encryptReceipt(plain: ByteArray): ByteArray
  companion object { fun setUp(binaryMessenger: BinaryMessenger, api: PaymentsHostApi?, messageChannelSuffix: String = "") }
}
class PaymentsFlutterApi(binaryMessenger: BinaryMessenger, messageChannelSuffix: String = "")
abstract class PaymentEventsStreamHandler : PaymentsPigeonEventChannelWrapper<PaymentEvent> // register(messenger, handler)
class FlutterError(val code: String, override val message: String? = null, val details: Any? = null) : RuntimeException()
```

Dart ints are `Int64`/`Long` natively. Enum cases are `.authorized` in Swift and `PaymentStatus.AUTHORIZED` in Kotlin.

## Swift implementation

```swift
final class PaymentsBridge: PaymentsHostApi {
  private let sdk: PaymentSDK
  private let flutterApi: PaymentsFlutterApi
  let events = PaymentEventsHandler()

  private init(messenger: FlutterBinaryMessenger, sdk: PaymentSDK) {
    self.sdk = sdk
    flutterApi = PaymentsFlutterApi(binaryMessenger: messenger)
  }

  /// Call once per engine.
  static func attach(to engine: FlutterEngine, sdk: PaymentSDK = .shared) {
    let bridge = PaymentsBridge(messenger: engine.binaryMessenger, sdk: sdk)
    PaymentsHostApiSetup.setUp(binaryMessenger: engine.binaryMessenger, api: bridge)
    PaymentEventsStreamHandler.register(with: engine.binaryMessenger, streamHandler: bridge.events)
    sdk.onSessionExpired = { [weak bridge] reason in
      DispatchQueue.main.async { bridge?.flutterApi.onSessionExpired(reason: reason) { _ in } }
    }
  }

  func nativeBridgeVersion() throws -> Int64 { bridgeVersion }

  func pay(request: PaymentRequest, completion: @escaping (Result<PaymentResult, Error>) -> Void) {
    events.sink?.success(SheetPresented())
    sdk.charge(amount: request.amountMinor, currency: request.currency) { outcome in
      DispatchQueue.main.async {
        switch outcome {
        case .success(let id):
          completion(.success(PaymentResult(status: .authorized, transactionId: id)))
        case .failure(let error as PaymentSDK.SDKError):
          // Finite, documented codes: the Dart side switches on them.
          completion(.failure(PigeonError(code: error.code, message: error.message, details: nil)))
        case .failure(let error):
          completion(.failure(PigeonError(code: "unknown", message: "\(error)", details: nil)))
        }
      }
    }
  }

  // @TaskQueue: runs on a background serial queue. No UIKit here.
  func encryptReceipt(plain: FlutterStandardTypedData) throws -> FlutterStandardTypedData {
    FlutterStandardTypedData(bytes: try sdk.encrypt(plain.data))
  }
}

final class PaymentEventsHandler: PaymentEventsStreamHandler {
  private(set) var sink: PigeonEventSink<PaymentEvent>?
  override func onListen(withArguments arguments: Any?, sink: PigeonEventSink<PaymentEvent>) { self.sink = sink }
  override func onCancel(withArguments arguments: Any?) { sink = nil }  // stop SDK observation here
}
```

With Pigeon 30 the host method becomes `func pay(request: PaymentRequest) async throws -> PaymentResult`. Throw `PigeonError` (not `FlutterError`, which isn't a Swift `Error`).

## Kotlin implementation

```kotlin
class PaymentsBridge private constructor(messenger: BinaryMessenger, private val sdk: PaymentSdk) : PaymentsHostApi {
  private val flutterApi = PaymentsFlutterApi(messenger)
  private val main = Handler(Looper.getMainLooper())
  val events = PaymentEventsHandler()

  override fun nativeBridgeVersion(): Long = bridgeVersion

  override fun pay(request: PaymentRequest, callback: (Result<PaymentResult>) -> Unit) {
    events.sink?.success(SheetPresented())
    sdk.charge(request.amountMinor, request.currency) { txId, errorCode ->
      main.post { // SDK callbacks arrive on SDK threads; reply on the main thread
        if (txId != null) callback(Result.success(PaymentResult(PaymentStatus.AUTHORIZED, txId)))
        else callback(Result.failure(FlutterError(errorCode ?: "unknown", "charge failed", null)))
      }
    }
  }

  // @TaskQueue: background thread.
  override fun encryptReceipt(plain: ByteArray): ByteArray = sdk.encrypt(plain)

  fun sessionExpired(reason: String) = main.post { flutterApi.onSessionExpired(reason) { } }

  companion object {
    fun attach(engine: FlutterEngine, sdk: PaymentSdk): PaymentsBridge {
      val messenger = engine.dartExecutor.binaryMessenger
      return PaymentsBridge(messenger, sdk).also {
        PaymentsHostApi.setUp(messenger, it)
        PaymentEventsStreamHandler.register(messenger, it.events)
      }
    }
  }
}

class PaymentEventsHandler : PaymentEventsStreamHandler() {
  var sink: PigeonEventSink<PaymentEvent>? = null
    private set
  override fun onListen(p0: Any?, sink: PigeonEventSink<PaymentEvent>) { this.sink = sink }
  override fun onCancel(p0: Any?) { sink = null }
}
```

With Pigeon 30: `override suspend fun pay(request: PaymentRequest): PaymentResult`. Generated code launches it in `CoroutineScope(Dispatchers.Main)`. Throw `FlutterError(code, message, details)`.

## Errors → typed Dart exceptions

The wire format of a reply is `[value]` on success and `[code, message, details]` on error. A missing handler replies `null`. Dart's generated code turns those into:

| Situation | Dart sees |
|---|---|
| Native throws `PigeonError`/`FlutterError` | `PlatformException(code: <your code>)` |
| Any other native exception | Swift: `code` = the error's description, `message` = its type name. Kotlin: `code` = exception class simple name, `message` = `toString()`. Unstable, so always throw your own codes |
| No `setUp` on this engine / wrong `messageChannelSuffix` | `PlatformException(code: 'channel-error')` |
| Non-null return got null | `PlatformException(code: 'null-error')` |
| Event stream error (`sink.error(code:…)`) | `PlatformException` emitted as a stream error |

Map them once, in the repository (full class):

```dart
final class PigeonPaymentsRepository implements PaymentsRepository {
  PigeonPaymentsRepository({bridge.PaymentsHostApi? hostApi, Stream<bridge.PaymentEvent>? events})
    : _hostApi = hostApi ?? bridge.PaymentsHostApi(),
      _events = events ?? bridge.paymentEvents(); // one EventChannel per call: create once

  final bridge.PaymentsHostApi _hostApi;
  final Stream<bridge.PaymentEvent> _events;

  @override
  Future<void> ensureCompatible() async {
    final native = await _guard(_hostApi.nativeBridgeVersion);
    if (native != bridge.bridgeVersion) {
      throw BridgeVersionMismatch(dart: bridge.bridgeVersion, native: native);
    }
  }

  @override
  Future<Receipt> pay({required int amountMinor, required String currency}) => _guard(() async {
    final result = await _hostApi.pay(
      bridge.PaymentRequest(amountMinor: amountMinor, currency: currency),
    );
    return Receipt(
      outcome: switch (result.status) {
        bridge.PaymentStatus.authorized => PaymentOutcome.authorized,
        bridge.PaymentStatus.declined => PaymentOutcome.declined,
        bridge.PaymentStatus.cancelled => PaymentOutcome.cancelled,
      },
      transactionId: result.transactionId,
    );
  });

  @override
  late final Stream<CheckoutProgress> progress = _events
      .map<CheckoutProgress>((e) => switch (e) {
            bridge.SheetPresented() => const CheckoutSheetShown(),
            bridge.ProgressChanged(:final fraction) => CheckoutProgressed(fraction),
          })
      .handleError(
        (Object e) => throw _map(e as PlatformException),
        test: (e) => e is PlatformException,
      );

  Future<T> _guard<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (e) {
      throw _map(e);
    }
  }

  PaymentFailure _map(PlatformException e) => switch (e.code) {
    'declined' => PaymentDeclined(e.message ?? 'declined'),
    'cancelled' => const PaymentCancelled(),
    'sdk-unavailable' || 'channel-error' => PaymentSdkUnavailable(e.message ?? e.code),
    _ => UnknownPaymentFailure('${e.code}: ${e.message}'),
  };
}
```

## Versioning the bridge

- `const int bridgeVersion` in the schema, plus `int nativeBridgeVersion()` returning the native compiled constant. The repository's `ensureCompatible()` runs at module startup. On mismatch, show a "please update" screen or disable the feature, and report it (observability-skill).
- **Additive changes** (new method, new nullable field at the end) don't need a bump when old native code never receives them. **Renames, removals, reordered fields or type changes** always need a bump: Pigeon encodes data classes as positional lists, so field order is the wire format.
- Channel names contain the Dart package name (`dev.flutter.pigeon.<dartPackageName>.<Api>.<method>`). Set `dartPackageName` explicitly so a package rename doesn't break the host.

## Multiple engines and instances

- Each engine has its own `BinaryMessenger`: call `setUp`/`register` once per engine, and keep per-engine state in the bridge object (not in statics).
- Several instances on the **same** engine (e.g. two camera previews) use `messageChannelSuffix:` on both sides (`PaymentsHostApi(messageChannelSuffix: 'cam2')`) and `instanceName` for event channels.
- Tear down: `setUp(..., api: nil/null)` when a bridge must stop answering before its engine dies.

## Raw channels (BinaryCodec) on the host

```swift
final class FrameChannel {
  private let channel: FlutterBasicMessageChannel
  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterBasicMessageChannel(
      name: "app/frames", binaryMessenger: messenger,
      codec: FlutterBinaryCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?())   // handler off the main thread
    channel.setMessageHandler { message, reply in
      guard let data = message as? Data else { return reply(nil) }
      // parse [count:int32][pad][float64…] here
      reply(nil)
    }
  }
  func push(_ frame: Data) { channel.sendMessage(frame) } // main thread only
}
```

```kotlin
class FrameChannel(messenger: BinaryMessenger) {
  private val channel = BasicMessageChannel(
    messenger, "app/frames", BinaryCodec.INSTANCE_DIRECT, messenger.makeBackgroundTaskQueue(),
  )
  init {
    channel.setMessageHandler { message, reply ->
      // Direct ByteBuffer, valid only during this call: copy what you keep.
      val bytes = ByteArray(message?.remaining() ?: 0).also { message?.get(it) }
      reply.reply(null)
    }
  }
  fun push(frame: ByteBuffer) = channel.send(frame) // main thread; direct buffer avoids a copy
}
```

`BinaryCodec.INSTANCE_DIRECT` hands the handler the engine's direct buffer without copying. `BinaryCodec.INSTANCE` copies it into a fresh buffer, which is safe to keep.

## Backpressure on event streams

An `EventChannel` pushes as fast as native calls `success`. Pausing a Dart subscription doesn't stop the native side: events queue in the engine and on the UI isolate.

1. **Coalesce natively:** keep the latest value and emit on a timer or display link (≤ 60/120 Hz), or accumulate a batch (`SensorBatch` with `Int64List timestampsUs` + `Float64List samples`) and emit once per frame.
2. **Drop natively** when the previous batch is still in flight (an `AtomicBoolean` / serial queue flag).
3. **Credit protocol** for lossless high volume: Dart calls `@HostApi void requestBatches(int credits)`. Native sends at most that many batches and waits for more credits. Dart grants credits after processing.
4. Dart-side `throttle`/`sample` (rxdart) only reduces Dart work after the transfer cost was already paid. Use it for UI rate, not for transport.

## Measuring latency

```dart
Future<T> measured<T>(String name, Future<T> Function() call) async {
  final sw = Stopwatch()..start();
  final task = TimelineTask()..start('bridge:$name'); // visible in DevTools timeline
  try {
    return await call();
  } finally {
    task.finish();
    if (kProfileMode || kDebugMode) debugPrint('bridge:$name ${sw.elapsedMicroseconds} µs');
  }
}
```

Measure in **profile** builds on device. Compare a no-op `ping()` host method (the transport floor) against real calls: the difference is your native work or main-thread contention. Feed p50/p95 into perf-dashboard-skill if installed.

## Tests

```dart
class _MockHostApi extends Mock implements bridge.PaymentsHostApi {}

setUpAll(() => registerFallbackValue(bridge.PaymentRequest(amountMinor: 0, currency: '')));

test('maps PlatformException codes to typed failures', () {
  when(() => hostApi.pay(any()))
      .thenThrow(PlatformException(code: 'declined', message: 'insufficient'));
  expect(repository.pay(amountMinor: 1, currency: 'EUR'), throwsA(isA<PaymentDeclined>()));
});
```

Wire-level contract test (no mocks of generated code, exercises the codec):

```dart
const _pay = 'dev.flutter.pigeon.my_flutter.PaymentsHostApi.pay';

test('native error reply → typed failure', () {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMessageHandler(_pay, (_) async =>
      bridge.PaymentsHostApi.pigeonChannelCodec.encodeMessage(<Object?>['cancelled', 'user closed', null]));
  addTearDown(() => messenger.setMockMessageHandler(_pay, null));

  expect(
    PigeonPaymentsRepository(events: const Stream.empty()).pay(amountMinor: 1, currency: 'EUR'),
    throwsA(isA<PaymentCancelled>()),
  );
});
```

`dartTestOut` (generated test handlers) is deprecated: mock or fake the generated Dart API instead. Event streams are top-level functions, which is why the repository takes the `Stream` as a constructor parameter.
