# FFI, build hooks and direct interop

Verified Nov 2026: the package below was created with `flutter create --template=package_ffi` on Flutter 3.41.9, then rewritten. `dart run tool/ffigen.dart` generated the bindings, `dart analyze` is clean, and `dart test` builds the C code through the hook and passes with no experiment flags.

## Versions that resolve with Flutter 3.41

```yaml
# packages/native_codec/pubspec.yaml
environment:
  sdk: ^3.11.0
dependencies:
  code_assets: ^1.2.1        # 2.x needs meta ^1.19 → conflicts with Flutter 3.41's meta pin
  ffi: ^2.1.4
  hooks: ^2.0.2
  native_toolchain_c: ^0.19.2   # 0.19.3+ needs meta ^1.19
dev_dependencies:
  ffigen: ^21.0.0            # 22+ needs code_assets 2.x
  test: ^1.28.0
```

Build hooks (formerly "native assets") need no experiment flag since Dart 3.10 / Flutter 3.38. `flutter run/build/test` and `dart test` run `hook/build.dart` automatically. On Flutter 3.41 the tool still logs "You are using the dart build hooks feature which is currently in preview", so pin the hook packages and re-test on every Flutter upgrade. Observed: `flutter build ios-framework` runs the hook and produces a signed `native_codec.framework` (in `build/native_assets/ios/`) for the module. Link hooks (tree-shaking native code) arrive with Dart 3.13.

## Layout

```
packages/native_codec/
  hook/build.dart                  # compiles src/*.c per target (iOS, Android ABIs, host for tests)
  src/native_codec.h, .c
  tool/ffigen.dart                 # binding generator script (Dart config, not YAML)
  lib/src/native_codec.g.dart      # generated @Native externals (commit it)
  lib/native_codec.dart            # the idiomatic Dart API: the only public surface
```

The Flutter module depends on it via `path:`. No Podfile or Gradle changes: the hook's code asset is bundled into the app (or into the module's frameworks/AAR).

## C header

```c
#include <stdint.h>

#if _WIN32
#define EXPORT __declspec(dllexport)
#else
#define EXPORT __attribute__((visibility("default")))
#endif

typedef struct Codec Codec;                      // opaque to Dart

EXPORT Codec* codec_create(int32_t level);       // caller owns → codec_destroy
EXPORT void codec_destroy(Codec* codec);
/// Returns bytes written, or -1 if cap is too small.
EXPORT int64_t codec_encode(Codec* codec, const uint8_t* in, int64_t len, uint8_t* out, int64_t cap);
EXPORT uint32_t adler32(const uint8_t* data, int64_t len);   // pure, fast
```

Document ownership in the header (who frees what). Design the C API for batches (`ptr + len`), not per-element calls.

## hook/build.dart

```dart
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:native_toolchain_c/native_toolchain_c.dart';

void main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) return;
    await CBuilder.library(
      name: 'native_codec',
      // Asset id = package:native_codec/src/native_codec.g.dart, the default
      // asset id of the @Native functions declared in that library.
      assetName: 'src/native_codec.g.dart',
      sources: ['src/native_codec.c'],
    ).run(input: input, output: output);
  });
}
```

For a prebuilt closed-source SDK, add `CodeAsset(package: input.packageName, name: '…', linkMode: DynamicLoadingBundled(), file: …)` to `output.assets.code` instead of compiling. For a system library: `LookupInProcess()` or `DynamicLoadingSystem(Uri.file('…'))`.

## tool/ffigen.dart (ffigen 21 API)

```dart
import 'dart:io';

import 'package:ffigen/ffigen.dart';

void main() {
  final packageRoot = Platform.script.resolve('../');
  FfiGenerator(
    output: Output(dartFile: packageRoot.resolve('lib/src/native_codec.g.dart')),
    headers: Headers(entryPoints: [packageRoot.resolve('src/native_codec.h')]),
    // Only our API, not everything stdint.h drags in.
    functions: Functions.includeSet({'codec_create', 'codec_destroy', 'codec_encode', 'adler32'}),
    structs: Structs.includeSet({'Codec'}),
  ).generate();
}
```

Run `dart run tool/ffigen.dart` (needs libclang: Xcode command-line tools on macOS). The output is `@Native` externals:

```dart
@ffi.Native<ffi.Pointer<Codec> Function(ffi.Int32)>()
external ffi.Pointer<Codec> codec_create(int level);

@ffi.Native<ffi.Void Function(ffi.Pointer<Codec>)>()
external void codec_destroy(ffi.Pointer<Codec> codec);

final class Codec extends ffi.Opaque {}
```

In ffigen 22+ the API becomes `FfiGenerator(output: Output(dart: DartOutput(path: …)), input: Input(entryPoints: …), visitors: …)`, and the YAML config is deprecated in 23. Regenerate after upgrading to Flutter 3.44.

## The Dart API: ownership rules in code

```dart
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'src/native_codec.g.dart' as c;

/// Owns one native Codec*. Call close(); the finalizer is only a leak safety net
/// (it runs at an unspecified time, and not at all on process exit).
final class NativeCodec implements Finalizable {
  NativeCodec({int level = 7}) : _ptr = c.codec_create(level) {
    if (_ptr == nullptr) throw StateError('codec_create returned NULL');
    _finalizer.attach(this, _ptr.cast(), detach: this);
  }

  static final _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<c.Codec>)>>(c.codec_destroy).cast(),
  );

  final Pointer<c.Codec> _ptr;
  bool _closed = false;

  /// Synchronous: small inputs only (it blocks the calling isolate).
  Uint8List encode(Uint8List input) {
    if (_closed) throw StateError('NativeCodec is closed');
    return using((arena) {                       // everything from arena is freed on return
      final inPtr = arena<Uint8>(input.length);
      inPtr.asTypedList(input.length).setAll(0, input);
      final outPtr = arena<Uint8>(input.length);
      final written = c.codec_encode(_ptr, inPtr, input.length, outPtr, input.length);
      if (written < 0) throw StateError('output buffer too small');
      return Uint8List.fromList(outPtr.asTypedList(written)); // copy out before free
    });
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _finalizer.detach(this);                     // don't double-free
    c.codec_destroy(_ptr);
  }
}

/// Leaf call directly on Dart-heap bytes: no copy, no thread-state transition.
/// Only for short functions that never call back into Dart or block.
@Native<Uint32 Function(Pointer<Uint8>, Int64)>(
  symbol: 'adler32',
  assetId: 'package:native_codec/src/native_codec.g.dart',
  isLeaf: true,
)
external int _adler32Leaf(Pointer<Uint8> data, int len);

int checksum(Uint8List bytes) => _adler32Leaf(bytes.address, bytes.length);

/// Long native work goes to a helper isolate, keeping the UI isolate's frame budget.
Future<Uint8List> encodeInBackground(Uint8List input, {int level = 7}) => Isolate.run(() {
  final codec = NativeCodec(level: level);
  try {
    return codec.encode(input);
  } finally {
    codec.close();
  }
});
```

Rules:

1. **Allocation:** temporaries go in `using((arena) {...})`, or `calloc`/`malloc` + `try/finally { calloc.free(p) }`. Never keep a `Pointer` or an `asTypedList` view past the free.
2. **Long-lived native objects:** a Dart class that `implements Finalizable` (keeps it alive during native calls), with an explicit `close()` and a `NativeFinalizer` attached using `detach: this`.
3. **Native memory handed to Dart without a copy:** `ptr.asTypedList(n, finalizer: calloc.nativeFree)` ties the free to the typed list's lifetime.
4. **`.address` on typed data** only works as an argument to an `isLeaf: true` call. The GC can't move the object during a leaf call.
5. **Strings:** `'x'.toNativeUtf8(allocator: arena)`, and `ptr.cast<Utf8>().toDartString()`. Check who frees strings returned by C.
6. **Threading:** an FFI call blocks the calling isolate for its full duration. Anything over ~1 ms goes through `Isolate.run`, or a long-lived worker isolate for stateful handles (pass addresses as `int`, not `Pointer`, between isolates).
7. **Callbacks from native threads:** `NativeCallable<…>.listener` (void returns, queued to the isolate). `NativeCallable.isolateLocal` only for synchronous callbacks on the same thread. Always `close()` the callable.

```dart
typedef ProgressFn = Void Function(Int32 percent);

Stream<int> nativeProgress(void Function(Pointer<NativeFunction<ProgressFn>>) start) {
  late final NativeCallable<ProgressFn> callable;
  final controller = StreamController<int>(onCancel: () => callable.close());
  callable = NativeCallable<ProgressFn>.listener(controller.add); // safe from any thread
  start(callable.nativeFunction);
  return controller.stream;
}
```

## Tests

```dart
test('encode round-trips', () async {
  final codec = NativeCodec(level: 7);
  addTearDown(codec.close);
  final input = Uint8List.fromList([1, 2, 3, 250]);
  final encoded = codec.encode(input);
  expect(NativeCodec(level: 7).encode(encoded), input);
  expect(await encodeInBackground(input), encoded);
});

test('checksum', () {
  expect(checksum(Uint8List.fromList('Wikipedia'.codeUnits)), 0x11E60398);
});
```

`dart test` compiles the C code for the host machine through the hook. Run ASan/Valgrind on the C library separately: Dart tests won't catch overruns. The app's repository layer still depends on an interface (`abstract interface class Codec`), so blocs and widget tests use a fake and never load native code.

## jnigen (Java/Kotlin/Android SDK)

- `jnigen` 1.1 generates bindings, and `jni` 1.2 (Flutter ≥ 3.35.6) is the runtime. Configure it in a Dart script (`JniGenerator(input: Input(classes: [...], sourcePath: [...]), output: Output(dart: DartOutput(path: …)))`) and run `dart run tool/jnigen.dart`. YAML config is deprecated. Needs JDK 17–21, CMake and a C toolchain.
- Every Java object returned to Dart is a JNI **global reference**. A `NativeFinalizer` frees it eventually. In loops, `using((arena) { obj.releasedBy(arena); })` or `obj.release()`.
- Calls run on the calling Dart thread, not on Android's main thread. UI-touching Android APIs still need to be posted to the main looper on the Kotlin side.
- Good fit: wide, synchronous SDK surfaces (e.g. a C++-free analytics SDK's getters). For async SDKs with callbacks and lifecycle, Pigeon over a small Kotlin wrapper is usually simpler.

## Apple APIs

- `ffigen` generates Obj-C bindings (with the `objective_c` runtime package) for Obj-C headers and for Swift APIs exposed with `@objc`. Plain Swift (structs, async, generics) needs an `@objc` wrapper class you write, or the **experimental** `swiftgen` 0.2.
- Obj-C objects are reference-counted through Dart finalizers. Main-thread-only UIKit APIs must be called on the platform thread, which Dart isolates are not by default. That's another reason Pigeon is the default for UI-adjacent SDKs.

## Choosing within direct interop

| Situation | Choice |
|---|---|
| You own C/C++/Rust code (codec, crypto, DSP, parser) | ffigen + build hook (this file) |
| Prebuilt `.so`/`.xcframework` with a C API | Build hook adding a `DynamicLoadingBundled` code asset + ffigen bindings |
| Rust without `extern "C"` | flutter_rust_bridge (third party) |
| Large synchronous Android SDK surface | jnigen |
| Async, lifecycle-heavy, UI-presenting SDK (payments sheet, camera UI) | Pigeon, not direct interop |
