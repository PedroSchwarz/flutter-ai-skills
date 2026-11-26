# Add-to-app: host integration (Flutter 3.41)

The Swift and Kotlin in this file were compile-checked against the Flutter 3.41.9 engine: `swiftc -typecheck` against `Flutter.xcframework`, and a Gradle `assembleDebug`.

## Repo layout

```
my_flutter/            # flutter create -t module --org com.example my_flutter
  lib/                 # module Dart code (entrypoints, router, features)
  pigeons/             # Pigeon schemas (input only)
  .ios/ .android/      # generated host shims: never edit, never commit
ios-host/              # existing iOS app
android-host/          # existing Android app
```

The module's `pubspec.yaml` has a `module:` block (`androidPackage`, `iosBundleIdentifier`). Plugins with native code work as in a normal app: they're registered by `GeneratedPluginRegistrant` (iOS) or automatically per engine (Android).

## iOS

### Option A: CocoaPods (host devs have the Flutter SDK)

```ruby
# ios-host/Podfile
platform :ios, '13.0'
flutter_application_path = '../my_flutter'
load File.join(flutter_application_path, '.ios', 'Flutter', 'podhelper.rb')

target 'Host' do
  install_all_flutter_pods(flutter_application_path)
end

post_install do |installer|
  flutter_post_install(installer) if defined?(flutter_post_install)
end
```

Run `flutter pub get` in the module, then `pod install` in the host. Open the `.xcworkspace`. The build phase recompiles Dart on every Xcode build. After adding a plugin, run `flutter pub get` and `pod install` again.

### Option B: embedded xcframeworks (host doesn't need Flutter)

```bash
flutter build ios-framework --output=../ios-host/Flutter
# → Flutter/{Debug,Profile,Release}/{Flutter,App,FlutterPluginRegistrant,<plugin>}.xcframework
#   --cocoapods     ship Flutter.podspec instead of Flutter.xcframework
#   --no-plugins    the host already builds the plugins' pods (avoids "Multiple commands produce")
#   --static        plugins as static frameworks: link, never embed
```

- Link with `$(CONFIGURATION)` in the path (`"Flutter/$(CONFIGURATION)/Flutter.xcframework"`) and set Framework Search Paths to `$(inherited) $(PROJECT_DIR)/Flutter/$(CONFIGURATION)/`. Never mix a Debug `App.xcframework` with a Release `Flutter.xcframework`: that crashes at runtime.
- **Embed & Sign** dynamic frameworks. Never embed static ones (`FlutterPluginRegistrant.xcframework`, `--static` plugins): App Store rejects "unexpected Mach-O header".
- **Toolchain gotcha (observed with Flutter 3.41.9 + Xcode 27.2):** `ios-framework` fails with `Binary …/iphonesimulator/Flutter.framework/Flutter does not contain architectures "x86_64 arm64"`, even though `lipo -info` lists both. Xcode 27's `lipo -verify_arch` accepts only one architecture per call, and the 3.41 tool passes two for the universal simulator slice. Device-only builds are unaffected. Until a Flutter release fixes this, build frameworks with an Xcode version the Flutter release supports, or use the CocoaPods route.
- Version the output (zip + checksum in an internal artifact store, or a binary pod) and bump `bridgeVersion` when the Pigeon schema changes.

### Option C: Swift Package Manager (Flutter 3.44+)

`flutter build swift-package --platform ios` produces `build/ios/SwiftPackages/` (`FlutterNativeIntegration` + `Scripts/flutter_integration.sh`). It's added as a local package with a scheme pre-action (`prebuild`) and a build phase (`assemble`). On 3.41 this command doesn't exist, and `enable-swift-package-manager` defaults to off. When migrating, remove the Podfile `podhelper` lines or the embedded xcframeworks first.

### Debug builds: `flutter attach` and iOS 26

- `Info-Debug.plist`: add `_dartVmService._tcp` to `NSBonjourServices` (plus `NSLocalNetworkUsageDescription`). **Debug only**: App Review rejects it in Release. Point the target's Info.plist File setting at `Info-$(CONFIGURATION).plist`.
- Debugging on iOS 26+ physical devices needs Flutter's LLDB init file in Scheme → Run → Options: `$(SRCROOT)/../my_flutter/.ios/Flutter/ephemeral/flutter_lldbinit` (CocoaPods; generate it with `flutter build ios --config-only`) or `$(PROJECT_DIR)/Flutter/flutter_lldbinit` (frameworks).
- Run the host from Xcode, then `cd my_flutter && flutter attach -d <device>`, then use `r`/`R`. With several engines, attach picks one VM service. Pass `--debug-url` if it picks the wrong one.

### AppDelegate, SceneDelegate and engines (Swift)

```swift
import Flutter
import UIKit

final class FlutterEngines {
  static let shared = FlutterEngines()

  private let group = FlutterEngineGroup(name: "host", project: nil)
  /// Prewarmed at launch; reused for every "main" Flutter screen.
  private(set) lazy var main: FlutterEngine = makeEngine(entrypoint: nil, route: "/")

  func makeEngine(entrypoint: String?, route: String, args: [String] = []) -> FlutterEngine {
    let options = FlutterEngineGroupOptions()
    options.entrypoint = entrypoint   // nil = main()
    options.initialRoute = route
    options.entrypointArgs = args     // List<String> args of the Dart entrypoint
    let engine = group.makeEngine(with: options)
    GeneratedPluginRegistrant.register(with: engine)  // import FlutterPluginRegistrant
    PaymentsBridge.attach(to: engine)                 // your Pigeon setUp, per engine
    return engine
  }
}

class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    _ = FlutterEngines.shared.main  // prewarm: Dart VM + isolate start now, not on first tap
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ application: UIApplication,
    configurationForConnecting connectingSceneSession: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
    configuration.delegateClass = SceneDelegate.self
    return configuration
  }
}

class SceneDelegate: FlutterSceneDelegate {}

/// Shared engine: only one FlutterViewController at a time.
func showMainFlutter(from presenter: UIViewController) {
  let engine = FlutterEngines.shared.main
  guard engine.viewController == nil else { return }
  presenter.present(FlutterViewController(engine: engine, nibName: nil, bundle: nil), animated: true)
}

/// Dedicated engine per checkout (spawned from the group, cheap).
final class CheckoutViewController: FlutterViewController {
  convenience init(orderId: String) {
    let engine = FlutterEngines.shared.makeEngine(
      entrypoint: "checkoutMain", route: "/checkout/\(orderId)", args: [orderId])
    self.init(engine: engine, nibName: nil, bundle: nil)
  }
}
```

- If the host can't subclass: `AppDelegate: UIResponder, UIApplicationDelegate, FlutterAppLifeCycleProvider`, forwarding to a `FlutterPluginAppLifeCycleDelegate`. `SceneDelegate: UIResponder, UIWindowSceneDelegate, FlutterSceneLifeCycleProvider` with `var sceneLifeCycleDelegate = FlutterPluginSceneLifeCycleDelegate()`, forwarding `scene(_:willConnectTo:options:)`, `sceneWillEnterForeground`, `scene(_:openURLContexts:)` and the other callbacks.
- Single-window apps: set `UIApplicationSupportsMultipleScenes` to NO.
- SwiftUI hosts: hold the engine in an `@Observable` app-level object (or the `FlutterAppDelegate` via `@UIApplicationDelegateAdaptor`) and wrap `FlutterViewController(engine:…)` in a `UIViewControllerRepresentable`.
- `flutterViewController.isAutoResizable = true` sizes the view to its Flutter content (for embedding a widget in a native layout). The root widget must handle unbounded constraints: no `ListView`/`LayoutBuilder` at the root.
- A dedicated engine is released with its last strong reference. Call `engine.destroyContext()` when you dispose it explicitly. The Dart VM itself never shuts down once started.

## Android

### Option A: AAR (host builds without Flutter)

```bash
cd my_flutter && flutter build aar --build-number 1.4.0   # → build/host/outputs/repo
```

```kotlin
// android-host/settings.gradle.kts
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.PREFER_SETTINGS)
    repositories {
        google()
        mavenCentral()
        maven("https://storage.googleapis.com/download.flutter.io")  // engine artifacts
        maven(url = "../my_flutter/build/host/outputs/repo")          // or your internal Maven
    }
}

// android-host/app/build.gradle.kts
android {
    defaultConfig {
        ndk { abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64") } // Flutter's AOT ABIs
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildTypes {
        create("profile") { initWith(getByName("debug")) }
    }
}
dependencies {
    debugImplementation("com.example.my_flutter:flutter_debug:1.4.0")
    add("profileImplementation", "com.example.my_flutter:flutter_profile:1.4.0")
    releaseImplementation("com.example.my_flutter:flutter_release:1.4.0")
}
```

Without the `abiFilters`, a host that ships an ABI Flutter doesn't build (e.g. `x86`) crashes on missing `libflutter.so`.

### Option B: source (monorepo, Flutter SDK available)

```kotlin
// android-host/settings.gradle.kts, after include(":app") (Kotlin DSL needs Flutter ≥ 3.27)
val filePath = settingsDir.parentFile.toString() + "/my_flutter/.android/include_flutter.groovy"
apply(from = File(filePath))

// app/build.gradle.kts
dependencies { implementation(project(":flutter")) }
```

### Application, engine group and cache (Kotlin)

```kotlin
class HostApplication : Application() {
  lateinit var engines: FlutterEngineGroup
    private set

  override fun onCreate() {
    super.onCreate()
    engines = FlutterEngineGroup(this)
    // Prewarm once; FlutterActivity/FlutterFragment look it up by id.
    FlutterEngineCache.getInstance().put(MAIN_ENGINE_ID, makeEngine(this, entrypoint = null, route = "/"))
  }

  fun makeEngine(context: Context, entrypoint: String?, route: String, args: List<String> = emptyList()): FlutterEngine {
    val dartEntrypoint =
      if (entrypoint == null) DartExecutor.DartEntrypoint.createDefault()
      else DartExecutor.DartEntrypoint(FlutterInjector.instance().flutterLoader().findAppBundlePath(), entrypoint)
    val engine = engines.createAndRunEngine(
      FlutterEngineGroup.Options(context)
        .setDartEntrypoint(dartEntrypoint)
        .setInitialRoute(route)
        .setDartEntrypointArgs(args),
    )
    PaymentsBridge.attach(engine) // Pigeon setUp per engine; plugins auto-register
    return engine
  }

  companion object { const val MAIN_ENGINE_ID = "main" }
}

// Show it
startActivity(FlutterActivity.withCachedEngine(HostApplication.MAIN_ENGINE_ID).build(context))
// Fragment inside a native screen
val fragment = FlutterFragment.withCachedEngine(HostApplication.MAIN_ENGINE_ID).build<FlutterFragment>()
```

- Declare `io.flutter.embedding.android.FlutterActivity` in the manifest with the `configChanges` list from the docs and `windowSoftInputMode="adjustResize"`. For translucent overlays: `.backgroundMode(BackgroundMode.transparent)` plus a theme with `windowIsTranslucent`.
- Cached engines are **not** destroyed when the activity finishes. Call `engine.destroy()` and `FlutterEngineCache.getInstance().remove(id)` yourself, e.g. on logout or `onTrimMemory`, if the screen is rare.
- `withNewEngine().initialRoute(...)` is fine for rarely shown screens only. The route can change per Intent, the entrypoint can't.
- `FlutterFragment` needs its host activity to forward `onPostResume`, `onNewIntent`, `onBackPressed`/predictive back, `onRequestPermissionsResult` and `onUserLeaveHint` (see the `FlutterFragment` docs).

## Navigation and arguments

| Direction | Mechanism |
|---|---|
| Native opens Flutter at a screen | `initialRoute` / `setInitialRoute` (before run) + go_router path params |
| Native opens Flutter with data | Small: route query/path params or `entrypointArgs`. Large or typed: Pigeon `@HostApi getCheckoutArgs()` pulled by Dart on start |
| Native moves a running cached engine | Pigeon `@FlutterApi go(location)` → `router.go(location)` |
| Flutter closes itself / returns a result | Pigeon `@HostApi dismiss(result)`. Native pops/dismisses and consumes the result |
| Flutter opens a native screen | Pigeon `@HostApi openNative(screen, args)`. Native pushes on its own stack |

Keep the native navigation stack the source of truth for native screens, and go_router for the Flutter screens inside one engine. Predictive back on Android and swipe-back on iOS: when go_router can't pop, `dismiss()` the container.

## Lifecycle and memory

- First `FlutterEngine` construction loads the engine library and starts the Dart VM (Android: on construction; iOS: on first `run`). Each engine adds an isolate plus UI/raster/IO threads. A group-spawned engine adds about 180 kB on top of the shared state, per the Flutter docs. Measure real numbers with Xcode Memory Graph / Android Studio Memory Profiler in profile builds.
- `AppLifecycleListener` / `WidgetsBindingObserver` in Dart receive the host's lifecycle per engine. An engine without a visible view gets `hidden`/`paused` and stops rendering, but timers and streams keep running. Pause polling in Dart on `paused`.
- Destroying the last engine of a group makes the next one pay the full cold cost again. Keep one warm engine alive if Flutter screens come back often.
- Release builds: AOT-compiled, no hot reload, no `flutter attach`. Profile builds exist for both AAR (`flutter_profile`) and frameworks (`Profile/`): use them for performance work.
