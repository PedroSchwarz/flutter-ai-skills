# Persisting state with hydrated_bloc (v11)

Use it for **user preferences and lightweight UI state**: theme, locale, onboarding seen, filters, drafts. Do **not** use it as a data cache for large lists, for secrets/tokens (use `flutter_secure_storage`), or as a source of truth that should come from the server.

## Setup

```dart
import 'package:flutter/foundation.dart';
import 'package:hydrated_bloc/hydrated_bloc.dart';
import 'package:path_provider/path_provider.dart';

// in bootstrap(), after WidgetsFlutterBinding.ensureInitialized()
HydratedBloc.storage = await HydratedStorage.build(
  storageDirectory: kIsWeb
      ? HydratedStorageDirectory.web
      : HydratedStorageDirectory((await getApplicationSupportDirectory()).path),
);
```

`getApplicationSupportDirectory()` survives OS cache cleanup. `getTemporaryDirectory()` (the README default) may be wiped.

## HydratedCubit

A preference with a single shape is a one-factory freezed class with `fromJson`. The cubit adds the schema version around it:

```dart
@freezed
abstract class ThemeState with _$ThemeState {
  const factory ThemeState({@Default(ThemeMode.system) ThemeMode mode}) = _ThemeState;

  factory ThemeState.fromJson(Map<String, dynamic> json) => _$ThemeStateFromJson(json);
}

class ThemeCubit extends HydratedCubit<ThemeState> {
  ThemeCubit({Storage? storage}) : super(const ThemeState(), storage: storage);

  static const _version = 1;

  void modeChanged(ThemeMode mode) => emit(state.copyWith(mode: mode));

  @override
  String get storagePrefix => 'ThemeCubit';

  @override
  ThemeState? fromJson(Map<String, dynamic> json) {
    if (json['v'] != _version) return null; // unknown or old schema: fall back to the initial state
    try {
      return ThemeState.fromJson(json);
    } on Object {
      return null; // corrupt data must never throw
    }
  }

  @override
  Map<String, dynamic>? toJson(ThemeState state) => {...state.toJson(), 'v': _version};
}
```

`ThemeMode` is a Flutter type, so this cubit lives in the app layer. For feature blocs, persist only plain-Dart values to keep `avoid_flutter_imports` satisfied.

Rules:
- `fromJson` must never throw on old or corrupt data. Return `null` to fall back to the initial state. The generated `fromJson` throws on a missing key or an unknown enum value, hence the `try`. (v10.1+ also has `onHydrationError:` → `HydrationErrorBehavior.overwrite`/`retain`.)
- **Version your schema:** write `'v'` into the JSON (as above), and in `fromJson` migrate or return `null` for unknown versions.
- Return `null` from `toJson` for variants you don't want persisted (`state is XStateLoading ? null : ...`). For a sealed state, persist only the variant that holds data, and restore into it.
- Persist the smallest useful subset (filter + sort), not the full status/data state.
- Multiple instances of the same type (e.g. one per room) must override `String get id => roomId;` so they don't overwrite each other.
- Override `storagePrefix` if you rename the class, otherwise existing users lose their stored state. The default prefix is the runtime type name, which obfuscation/minification can change, so **always override `storagePrefix` with a constant in release builds.**

```dart
@override
String get storagePrefix => 'ThemeCubit';
```

## Per-instance storage & testing (v11)

The optional `storage:` parameter (above) lets tests inject a mock. Prefer injecting `storage:` in tests over mutating the global `HydratedBloc.storage`.

## Logout

```dart
await HydratedBloc.storage.clear(); // wipes all hydrated state
```

Call it from the logout flow in the app layer. If only some blocs hold user-specific data, call `cubit.clear()` on those instances instead.
