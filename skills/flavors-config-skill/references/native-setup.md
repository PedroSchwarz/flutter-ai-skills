# Native flavor setup

If the project has no flavors yet and many apps share this setup, `flutter_flavorizr` (^2.6.0) can generate the Android, iOS and macOS parts from one YAML file. Review its diff like hand-written code. The manual setup below is what it produces.

## Android (Kotlin DSL, `android/app/build.gradle.kts`)

```kotlin
android {
    // ...
    flavorDimensions += "environment"
    productFlavors {
        create("development") {
            dimension = "environment"
            applicationIdSuffix = ".dev"
            versionNameSuffix = "-dev"
            resValue("string", "app_name", "MyApp Dev")
        }
        create("staging") {
            dimension = "environment"
            applicationIdSuffix = ".stg"
            versionNameSuffix = "-stg"
            resValue("string", "app_name", "MyApp Staging")
        }
        create("production") {
            dimension = "environment"
            resValue("string", "app_name", "MyApp")
        }
    }
}
```

```xml
<!-- android/app/src/main/AndroidManifest.xml -->
<application android:label="@string/app_name" ...>
```

- `--flavor development` runs the Gradle task `assembleDevelopmentDebug`/`Release`. Flavor names are case-sensitive and must match.
- Don't also define `app_name` in `res/values/strings.xml`. A duplicate resource fails the build.
- Per-flavor resources go in `android/app/src/<flavor>/`: `res/mipmap-*` (icons) and `google-services.json`. The Google Services plugin picks `src/<flavor>/google-services.json` automatically.
- Signing: one release `signingConfig` read from `key.properties`, or from CI secrets (never committed). Use per-flavor signing only if the store listings require different keys.

## iOS (Xcode)

Flutter maps `--flavor X` to an Xcode **scheme named `X`** and to build configurations named `Debug-X`, `Release-X` and `Profile-X`.

1. **Project → Info → Configurations:** duplicate Debug, Release and Profile once per flavor, giving `Debug-development`, `Release-development`, `Profile-development`, `Debug-staging`, and so on. Keep the three originals for tooling, or delete them only if nothing references them.
2. **Product → Scheme → Manage Schemes:** duplicate `Runner` into `development`, `staging` and `production`. Check **Shared**, so the schemes are committed. In each scheme, point Run, Test and Analyze at `Debug-<flavor>`, Profile at `Profile-<flavor>`, and Archive at `Release-<flavor>`.
3. **Runner target → Build Settings**, per configuration:
   - `PRODUCT_BUNDLE_IDENTIFIER` = `com.example.myapp.dev` / `.stg` / (none)
   - a user-defined setting `APP_DISPLAY_NAME` = `MyApp Dev` / `MyApp Staging` / `MyApp`
   - `ASSETCATALOG_COMPILER_APPICON_NAME` = `AppIcon-development` / `AppIcon-staging` / `AppIcon`
4. **Info.plist:** `CFBundleDisplayName` = `$(APP_DISPLAY_NAME)`.
5. **CocoaPods projects** (if `ios/Podfile` exists), so pods build for the new configurations:

```ruby
project 'Runner', {
  'Debug-development' => :debug, 'Profile-development' => :release, 'Release-development' => :release,
  'Debug-staging' => :debug, 'Profile-staging' => :release, 'Release-staging' => :release,
  'Debug-production' => :debug, 'Profile-production' => :release, 'Release-production' => :release,
}
```

   Swift Package Manager projects don't need this.
6. **Firebase per flavor on iOS:** keep `ios/config/<flavor>/GoogleService-Info.plist`, and add a **Run Script** build phase *before* "Copy Bundle Resources" that copies the right file:

```bash
cp "${PROJECT_DIR}/config/${CONFIGURATION##*-}/GoogleService-Info.plist" "${BUILT_PRODUCTS_DIR}/${PRODUCT_NAME}.app/GoogleService-Info.plist"
```

   `${CONFIGURATION##*-}` turns `Release-staging` into `staging`.

macOS works the same way in `macos/Runner.xcodeproj` (with the same scheme and configuration naming).

## Firebase options in Dart

```bash
flutterfire configure --project=myapp-dev  --out=lib/firebase/firebase_options_development.dart \
  --ios-bundle-id=com.example.myapp.dev --android-package-name=com.example.myapp.dev
flutterfire configure --project=myapp-prod --out=lib/firebase/firebase_options_production.dart \
  --ios-bundle-id=com.example.myapp --android-package-name=com.example.myapp
```

```dart
FirebaseOptions firebaseOptionsFor(Flavor flavor) => switch (flavor) {
      Flavor.development => dev.DefaultFirebaseOptions.currentPlatform,
      Flavor.staging => stg.DefaultFirebaseOptions.currentPlatform,
      Flavor.production => prod.DefaultFirebaseOptions.currentPlatform,
    };

// bootstrap, before setupLocator:
await Firebase.initializeApp(options: firebaseOptionsFor(config.flavor));
```

Firebase options are public identifiers, so committing them is fine. Restrict the API keys by app id in the Google Cloud console.

## Icons

`flutter_launcher_icons` (^0.14.4) reads `flutter_launcher_icons-<flavor>.yaml` for each flavor:

```yaml
# flutter_launcher_icons-development.yaml
flutter_launcher_icons:
  android: true
  ios: true
  image_path: assets/icon/icon_dev.png   # same icon with a "DEV" ribbon
```

Then run `dart run flutter_launcher_icons`. It writes to `android/app/src/<flavor>/res` and to `AppIcon-<flavor>` asset catalogs, which match the build settings above.

## CI

```bash
flutter build appbundle --release --flavor production --dart-define-from-file=config/production.json
flutter build ipa       --release --flavor production --dart-define-from-file=config/production.json \
  --export-options-plist=ios/ExportOptions.plist
```

Add `--obfuscate --split-debug-info=build/symbols` for store builds, and upload the symbols to the crash reporter (Sentry or Crashlytics). Without them, stack traces can't be read.
