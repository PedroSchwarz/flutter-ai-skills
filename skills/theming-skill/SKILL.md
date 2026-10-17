---
name: theming-skill
description: Material 3 theming and a small design system for Flutter (3.41). Covers ColorScheme.fromSeed light/dark themes, component themes (the *ThemeData classes), typography with bundled fonts, design tokens as ThemeExtension (spacing, semantic colors) with BuildContext accessors, dark mode with a persisted ThemeCubit, contrast checks, and replacing hardcoded colors/sizes. Use when creating or refactoring ThemeData, adding brand colors or spacing tokens, implementing dark mode, fixing inconsistent styling, or reviewing widgets with hardcoded Colors/TextStyles/paddings. Trigger on ThemeData, ColorScheme, ThemeExtension, TextTheme, darkTheme, ThemeMode, Colors., withOpacity, design system, tokens.
---

# Theming

Theme code is plain Flutter. Only the dark-mode switch needs app state, and there's a bloc version and a `ValueNotifier` version. Read the existing theme first. **Extend it rather than replacing it.**

## Rules

1. **One theme source, in `app/theme/`:** `AppTheme.light()`/`dark()` and the tokens. Features never build `ThemeData`.
2. **Widgets never hardcode style.**
   - Colors come from `context.colors` (the `ColorScheme` roles) or `context.appColors` (semantic extras).
   - Text comes from `context.textStyles` (`textTheme`) plus `copyWith` for one-off weight or color changes.
   - Spacing and radii come from `context.spacing`.

   No `Colors.blue`, no `Color(0xFF...)`, no `TextStyle(fontSize: 17)`, no magic `EdgeInsets.all(13)` in feature code.
3. **Generate schemes from a seed.** Use `ColorScheme.fromSeed(seedColor:, brightness:)` for both brightnesses. Override individual roles only when the brand requires it. Use the M3 roles as intended:
   - `primary`/`onPrimary` for key actions
   - `surface`/`onSurface` for backgrounds and text
   - `surfaceContainer*` for cards and sheets
   - `error`/`onError`

   `background`/`onBackground` have been deprecated since Flutter 3.18. Use `surface`/`onSurface`.
4. **Every background color has an "on" color**, and the pair meets **4.5:1** contrast for body text (3:1 for large text and icons). Custom semantic colors come in pairs (`success`/`onSuccess`), and a test checks the ratio.
5. **Tokens are `ThemeExtension`s** with `copyWith` and `lerp`. `lerp` makes theme changes animate (`AnimatedTheme`/`MaterialApp` interpolate extensions too). Read them through a `BuildContext` extension. Don't call `Theme.of(context).extension<...>()!` at call sites.
6. **Component themes over per-widget styling.** Set `FilledButtonThemeData`, `InputDecorationThemeData`, `CardThemeData` and friends once. `ThemeData` now takes the `*ThemeData` classes (`CardThemeData`, `DialogThemeData`, `TabBarThemeData`). `appBarTheme` and `inputDecorationTheme` still accept both the old and the new type during the migration, so pass `AppBarThemeData`/`InputDecorationThemeData`. The `*Theme` widgets (`CardTheme`, ...) are for local subtree overrides only.
7. **Bundle fonts.** Declare them in `pubspec.yaml` `fonts:` and set `ThemeData(fontFamily:)`. Don't fetch them at runtime (google_fonts' default), which flashes the fallback font and fails offline. If you use `google_fonts`, ship the files as assets and set `GoogleFonts.config.allowRuntimeFetching = false`.
8. **Use `Color.withValues(alpha: 0.5)`**, not the deprecated `withOpacity`. Prefer a scheme role over alpha-blending a color.
9. **Build `ThemeData` once.** Keep the light and dark themes as fields of the App State (or `static final`), not created inside `build()`. They're compared on every rebuild.
10. **Dark mode is user-selectable and persisted:** `ThemeMode.system` by default, held in one app-scoped place (a `HydratedCubit<ThemeMode>`, a Riverpod notifier, or a `ValueNotifier` saved to shared_preferences). `MaterialApp.router(theme:, darkTheme:, themeMode:)` picks the right one.
11. **Text scales.** Never set fixed heights on text containers, and never clamp `TextScaler` globally to fix a layout.

## Tokens

```dart
// app/theme/app_tokens.dart
/// Spacing scale. Widgets use these instead of literal numbers.
@immutable
final class AppSpacing extends ThemeExtension<AppSpacing> {
  const AppSpacing({this.xs = 4, this.sm = 8, this.md = 16, this.lg = 24, this.xl = 32});

  final double xs;
  final double sm;
  final double md;
  final double lg;
  final double xl;

  @override
  AppSpacing copyWith({double? xs, double? sm, double? md, double? lg, double? xl}) =>
      AppSpacing(xs: xs ?? this.xs, sm: sm ?? this.sm, md: md ?? this.md, lg: lg ?? this.lg, xl: xl ?? this.xl);

  @override
  AppSpacing lerp(AppSpacing? other, double t) {
    if (other == null) return this;
    return AppSpacing(
      xs: lerpDouble(xs, other.xs, t)!,
      sm: lerpDouble(sm, other.sm, t)!,
      md: lerpDouble(md, other.md, t)!,
      lg: lerpDouble(lg, other.lg, t)!,
      xl: lerpDouble(xl, other.xl, t)!,
    );
  }
}

/// Semantic colors Material's ColorScheme doesn't have. Each with its "on" color for contrast.
@immutable
final class AppColors extends ThemeExtension<AppColors> {
  const AppColors({
    required this.success,
    required this.onSuccess,
    required this.warning,
    required this.onWarning,
  });

  static const light = AppColors(
    success: Color(0xFF1B7F3B),
    onSuccess: Color(0xFFFFFFFF),
    warning: Color(0xFF8A5300),
    onWarning: Color(0xFFFFFFFF),
  );

  static const dark = AppColors(
    success: Color(0xFF7DDB95),
    onSuccess: Color(0xFF00391A),
    warning: Color(0xFFFFB95C),
    onWarning: Color(0xFF4A2800),
  );

  final Color success;
  final Color onSuccess;
  final Color warning;
  final Color onWarning;

  @override
  AppColors copyWith({Color? success, Color? onSuccess, Color? warning, Color? onWarning}) => AppColors(
        success: success ?? this.success,
        onSuccess: onSuccess ?? this.onSuccess,
        warning: warning ?? this.warning,
        onWarning: onWarning ?? this.onWarning,
      );

  @override
  AppColors lerp(AppColors? other, double t) {
    if (other == null) return this;
    return AppColors(
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      onWarning: Color.lerp(onWarning, other.onWarning, t)!,
    );
  }
}

extension AppThemeContext on BuildContext {
  ThemeData get theme => Theme.of(this);
  ColorScheme get colors => Theme.of(this).colorScheme;
  TextTheme get textStyles => Theme.of(this).textTheme;
  AppSpacing get spacing => Theme.of(this).extension<AppSpacing>()!;
  AppColors get appColors => Theme.of(this).extension<AppColors>()!;
}
```

## Theme

```dart
// app/theme/app_theme.dart
abstract final class AppTheme {
  static const _seed = Color(0xFF3D5AFE);
  static const _radius = 12.0;

  static ThemeData light() => _build(ColorScheme.fromSeed(seedColor: _seed), AppColors.light);

  static ThemeData dark() =>
      _build(ColorScheme.fromSeed(seedColor: _seed, brightness: Brightness.dark), AppColors.dark);

  static ThemeData _build(ColorScheme scheme, AppColors appColors) {
    final base = ThemeData(colorScheme: scheme, fontFamily: 'Inter'); // bundled in pubspec, not fetched
    const shape = RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(_radius)));
    return base.copyWith(
      extensions: [const AppSpacing(), appColors],
      scaffoldBackgroundColor: scheme.surface,
      appBarTheme: AppBarThemeData(
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        scrolledUnderElevation: 2,
        centerTitle: false,
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLow,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: shape,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: shape),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(48), shape: shape),
      ),
      inputDecorationTheme: InputDecorationThemeData(
        filled: true,
        fillColor: scheme.surfaceContainerHighest,
        border: const OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(_radius)),
          borderSide: BorderSide.none,
        ),
      ),
      dialogTheme: DialogThemeData(shape: shape, backgroundColor: scheme.surfaceContainerHigh),
      snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
      textTheme: base.textTheme.copyWith(
        titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
    );
  }
}
```

```yaml
# pubspec.yaml
flutter:
  fonts:
    - family: Inter
      fonts:
        - asset: assets/fonts/Inter-Regular.ttf
        - asset: assets/fonts/Inter-Medium.ttf
          weight: 500
        - asset: assets/fonts/Inter-SemiBold.ttf
          weight: 600
```

## Using it in widgets

```dart
class StatusChip extends StatelessWidget {
  const StatusChip({super.key, required this.label, required this.done});
  final String label;
  final bool done;

  @override
  Widget build(BuildContext context) {
    final colors = context.appColors;
    final background = done ? colors.success : colors.warning;
    final foreground = done ? colors.onSuccess : colors.onWarning;
    return DecoratedBox(
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(context.spacing.sm)),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: context.spacing.sm, vertical: context.spacing.xs),
        child: Text(label, style: context.textStyles.labelMedium?.copyWith(color: foreground)),
      ),
    );
  }
}
```

## Dark mode wiring

With bloc (`ThemeCubit` is a `HydratedCubit<ThemeState>` with `mode` and `modeChanged(ThemeMode)`):

```dart
class _AppState extends State<App> {
  final _themeCubit = locator<ThemeCubit>();      // app-scoped singleton
  final _light = AppTheme.light();                // built once
  final _dark = AppTheme.dark();
  late final GoRouter _router = createRouter(locator<AuthBloc>());

  @override
  Widget build(BuildContext context) => BlocBuilder<ThemeCubit, ThemeState>(
        bloc: _themeCubit,
        builder: (context, state) => MaterialApp.router(
          theme: _light,
          darkTheme: _dark,
          themeMode: state.mode,                    // system / light / dark
          routerConfig: _router,
        ),
      );
}
```

Without a state management package:

```dart
// theming without bloc: ThemeMode in a ValueNotifier
class ThemeModeApp extends StatefulWidget {
  const ThemeModeApp({super.key, required this.themeMode, required this.home});
  final ValueNotifier<ThemeMode> themeMode;
  final Widget home;
  @override
  State<ThemeModeApp> createState() => _ThemeModeAppState();
}

class _ThemeModeAppState extends State<ThemeModeApp> {
  final _light = ThemeData(colorSchemeSeed: Colors.indigo);
  final _dark = ThemeData(colorSchemeSeed: Colors.indigo, brightness: Brightness.dark);
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
        valueListenable: widget.themeMode,
        builder: (_, mode, _) => MaterialApp(theme: _light, darkTheme: _dark, themeMode: mode, home: widget.home),
      );
}
```

Load the saved mode before `runApp` (`ThemeMode.values.byName(await prefs.getString('theme_mode') ?? 'system')`) and save on change. With Riverpod, the same switch is `ref.watch(themeModeProvider)` in a `ConsumerWidget` root.

The settings screen offers the three modes and changes them through a callback (child widgets don't touch the cubit or notifier). Status bar and navigation bar colors follow the theme automatically through `AppBarThemeData`. For edge-to-edge screens without an app bar, use `AnnotatedRegion<SystemUiOverlayStyle>`.

## Migrating hardcoded styles

| Found | Replace with |
|---|---|
| `Colors.white` / `Colors.black` as a background or text color | `colors.surface` / `colors.onSurface` |
| `Colors.grey[600]` for secondary text | `colors.onSurfaceVariant` |
| `Colors.red` for errors | `colors.error` / `colors.onError` / `colors.errorContainer` |
| A brand green for "done" | `appColors.success` / `onSuccess` |
| `Colors.black.withOpacity(.1)` dividers | `colors.outlineVariant` |
| `TextStyle(fontSize: 22, fontWeight: w600)` | `textStyles.titleLarge` (adjust in the theme once) |
| `EdgeInsets.all(16)` | `EdgeInsets.all(context.spacing.md)` |
| Per-button `style: ElevatedButton.styleFrom(...)` | the component theme |

## Tests

```dart
double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final (hi, lo) = la > lb ? (la, lb) : (lb, la);
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  for (final (name, theme) in [('light', AppTheme.light()), ('dark', AppTheme.dark())]) {
    test('$name: extensions present', () {
      expect(theme.extension<AppSpacing>(), isNotNull);
      expect(theme.extension<AppColors>(), isNotNull);
    });
    test('$name: semantic colors meet 4.5:1 contrast', () {
      final c = theme.extension<AppColors>()!;
      expect(_contrast(c.success, c.onSuccess), greaterThanOrEqualTo(4.5));
      expect(_contrast(c.warning, c.onWarning), greaterThanOrEqualTo(4.5));
      expect(_contrast(theme.colorScheme.primary, theme.colorScheme.onPrimary), greaterThanOrEqualTo(4.5));
    });
    testWidgets('$name: widgets render with tokens', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: const Scaffold(body: StatusChip(label: 'Done', done: true)),
      ));
      expect(find.text('Done'), findsOneWidget);
    });
  }

  test('lerp between light and dark (theme animation)', () {
    final mid = AppColors.light.lerp(AppColors.dark, 0.5);
    expect(mid.success, isNot(AppColors.light.success));
    final themeMid = ThemeData.lerp(AppTheme.light(), AppTheme.dark(), 0.5);
    expect(themeMid.extension<AppSpacing>()!.md, 16);
  });
}
```

Run every theme-dependent widget test in **both** themes (loop over them as above). Golden tests, if the project uses them, should also cover both.

Optional, if installed: `accessibility-skill` (contrast and text scaling), `bloc-skill` (the persisted `ThemeCubit`).
