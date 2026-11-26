# Shared widget kit

The kit (`acme_ui`, or `lib/ui/` in a single package) is the most-imported code in the app. A bad parameter name costs one PR per feature to undo. Everything below was analyzed and tested on Flutter 3.41.9 with very_good_analysis.

## API principles

1. **Small, explicit inputs.** Required data first (`label`, `onPressed`), then optional styling. Name parameters after what the caller means (`isLoading`, `expand`), not how it's drawn (`showSpinner`, `width: double.infinity`).
2. **`onPressed: null` means disabled**, like Material. No separate `enabled` flag that can contradict it.
3. **Variants are an enum plus named constructors** (`AppButton.primary`, `AppButton.destructive`). The enum keeps `switch` exhaustive inside the widget, and the constructors read well at call sites.
4. **Slots for custom content:** `Widget? leading`, `Widget? action`. The kit sizes and colors what goes in the slot (`IconTheme.merge`), and the caller decides what it is. Prefer a slot over a new `IconData? icon` + `Color? iconColor` + `double? iconSize` triple.
5. **Theme tokens only:** `context.colors`, `context.textStyles`, `context.spacing` (theming-skill). No `Colors.*`, `Color(0x…)`, literal font sizes or paddings. Components read the theme, so dark mode and brand changes need no component edits.
6. **No business logic or app knowledge.** No blocs, repositories, `locator`, analytics, l10n lookups or navigation. Text arrives as already-localized `String`s, and actions arrive as callbacks.
7. **Accessible by default:** a semantic label even when the visual content changes (loading), 48 dp minimum targets (Material buttons already enforce this), and no fixed heights around text, so 200% text scaling works.
8. **Stateless unless the state is purely visual** (hover, expansion animation). Selection, values and errors come in from the caller.
9. **Don't wrap everything.** Wrap a Material widget only to pin a design decision (variants, sizes, loading). Otherwise theme it through component themes and let features use it directly.
10. **Breaking changes are deprecations first:** `@Deprecated('Use AppButton.destructive. Removed after 2027-03.')` for at least one release, with a `dart fix` data file (`lib/fix_data.yaml`) when the rename is mechanical.

## AppButton: variants, sizes, a slot, loading

```dart
// packages/design_system/lib/src/components/app_button.dart
import 'package:acme_ui/src/previews/kit_preview.dart';
import 'package:acme_ui/src/theme/app_tokens.dart';
import 'package:flutter/material.dart';

enum AppButtonVariant { primary, secondary, destructive }

enum AppButtonSize { medium, large }

/// The only button features use. Variants are an enum plus named constructors; content is a
/// label plus an optional icon slot. No business logic, no hardcoded colors.
class AppButton extends StatelessWidget {
  const AppButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.variant = AppButtonVariant.primary,
    this.size = AppButtonSize.medium,
    this.leading,
    this.isLoading = false,
    this.expand = false,
  });

  const AppButton.primary({
    required String label,
    required VoidCallback? onPressed,
    Key? key,
    Widget? leading,
    bool isLoading = false,
    bool expand = false,
  }) : this(
          key: key,
          label: label,
          onPressed: onPressed,
          leading: leading,
          isLoading: isLoading,
          expand: expand,
        );

  const AppButton.destructive({
    required String label,
    required VoidCallback? onPressed,
    Key? key,
    bool isLoading = false,
  }) : this(
          key: key,
          label: label,
          onPressed: onPressed,
          variant: AppButtonVariant.destructive,
          isLoading: isLoading,
        );

  final String label;

  /// Null disables the button. A loading button ignores taps but keeps its size.
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final AppButtonSize size;

  /// Slot, usually an `Icon`. Sized and colored by the button, not the caller.
  final Widget? leading;
  final bool isLoading;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final height = switch (size) {
      AppButtonSize.medium => 40.0,
      AppButtonSize.large => 52.0,
    };
    final (background, foreground) = switch (variant) {
      AppButtonVariant.primary => (colors.primary, colors.onPrimary),
      AppButtonVariant.secondary => (colors.secondaryContainer, colors.onSecondaryContainer),
      AppButtonVariant.destructive => (colors.error, colors.onError),
    };
    final style = FilledButton.styleFrom(
      backgroundColor: background,
      foregroundColor: foreground,
      minimumSize: Size(expand ? double.infinity : 64, height),
      padding: EdgeInsets.symmetric(horizontal: context.spacing.md),
    );
    final child = isLoading
        ? SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: foreground),
          )
        : Text(label);
    return Semantics(
      button: true,
      enabled: onPressed != null && !isLoading,
      label: isLoading ? label : null, // keep a label while the spinner replaces the text
      child: leading == null || isLoading
          ? FilledButton(onPressed: isLoading ? null : onPressed, style: style, child: child)
          : FilledButton.icon(onPressed: onPressed, style: style, icon: leading, label: child),
    );
  }
}

@KitPreview()
Widget appButtonVariants() => Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final variant in AppButtonVariant.values)
          AppButton(label: variant.name, variant: variant, onPressed: () {}),
        const AppButton(label: 'Disabled', onPressed: null),
        AppButton.primary(label: 'Saving', isLoading: true, onPressed: () {}),
        AppButton.destructive(label: 'Delete', onPressed: () {}),
        AppButton.primary(label: 'Add', leading: const Icon(Icons.add), onPressed: () {}),
      ],
    );
```

A new visual style is a new enum value handled in one `switch`. A new screen-specific need ("a button with a badge") is a slot or a new component, not another `bool`.

## EmptyState: slots instead of flags

```dart
// packages/design_system/lib/src/components/empty_state.dart
/// Slots instead of flags: the caller passes the icon and an optional action widget,
/// so the kit does not grow a parameter per screen.
class EmptyState extends StatelessWidget {
  const EmptyState({required this.title, super.key, this.message, this.icon, this.action});

  final String title;
  final String? message;
  final Widget? icon;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final spacing = context.spacing;
    return Center(
      child: Padding(
        padding: EdgeInsets.all(spacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon case final icon?)
              IconTheme.merge(
                data: IconThemeData(size: 48, color: context.colors.onSurfaceVariant),
                child: icon,
              ),
            SizedBox(height: spacing.md),
            Text(title, style: context.textStyles.titleMedium, textAlign: TextAlign.center),
            if (message case final message?) ...[
              SizedBox(height: spacing.sm),
              Text(
                message,
                style: context.textStyles.bodyMedium?.copyWith(color: context.colors.onSurfaceVariant),
                textAlign: TextAlign.center,
              ),
            ],
            if (action case final action?) ...[SizedBox(height: spacing.lg), action],
          ],
        ),
      ),
    );
  }
}
```

A feature composes kit pieces: `EmptyState(title: l10n.noTodos, icon: const Icon(Icons.inbox), action: AppButton.primary(label: l10n.add, onPressed: _add))`.

## Package surface

```dart
// packages/design_system/lib/acme_ui.dart
/// Design system: tokens, theme and stateless components. No blocs, repositories or l10n.
library;

export 'src/components/app_button.dart';
export 'src/components/empty_state.dart';
export 'src/theme/app_theme.dart';
export 'src/theme/app_tokens.dart';
```

Tokens (`AppSpacing`, semantic colors as `ThemeExtension`s) and `AppTheme.light()/dark()` live in the kit, so the app, the catalog and tests all use the same theme. Their full code is in theming-skill.

## Tests

```dart
// packages/design_system/test/app_button_test.dart
Widget _host(Widget child, {ThemeData? theme}) =>
    MaterialApp(theme: theme ?? AppTheme.light(), home: Scaffold(body: Center(child: child)));

void main() {
  testWidgets('calls onPressed', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(AppButton(label: 'Save', onPressed: () => taps++)));
    await tester.tap(find.text('Save'));
    expect(taps, 1);
  });

  testWidgets('loading ignores taps and keeps a semantic label', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(AppButton(label: 'Save', isLoading: true, onPressed: () => taps++)));
    await tester.tap(find.byType(AppButton));
    expect(taps, 0);
    expect(find.bySemanticsLabel('Save'), findsOneWidget);
  });

  for (final (name, theme) in [('light', AppTheme.light()), ('dark', AppTheme.dark())]) {
    testWidgets('golden: variants ($name)', tags: ['golden'], (tester) async {
      await tester.pumpWidget(_host(
        RepaintBoundary(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final variant in AppButtonVariant.values)
                Padding(
                  padding: const EdgeInsets.all(4),
                  child: AppButton(label: variant.name, variant: variant, onPressed: () {}),
                ),
              const AppButton(label: 'disabled', onPressed: null),
            ],
          ),
        ),
        theme: theme,
      ));
      await expectLater(find.byType(Column).first, matchesGoldenFile('goldens/app_button_$name.png'));
    });
  }
}
```

```yaml
# packages/design_system/dart_test.yaml: declares the tag so `--exclude-tags golden` works
tags:
  golden:
```

- Generate or refresh with `flutter test --update-goldens`, and review the PNG diff in the PR like code.
- `flutter_test` renders text with the Ahem test font (black boxes) unless fonts are loaded. That's deterministic, and enough to catch layout, color and size regressions. To see real glyphs, load the bundled font with `FontLoader` in `flutter_test_config.dart`, or use `alchemist` (`^0.14.1` on Flutter 3.41; 0.15 needs 3.44), which also separates CI goldens from platform goldens.
- Goldens differ across OSes. Generate and compare them on one (the CI image), and skip them elsewhere with `--exclude-tags golden`.
- Cover light and dark, the largest text scale you support, and every variant. Accessibility checks (`meetsGuideline(androidTapTargetGuideline)`, `textContrastGuideline`) belong here too (accessibility-skill).

## Widget previews (`@Preview`, experimental in 3.41)

Flutter's built-in previewer renders annotated functions live in the IDE (Android Studio, IntelliJ, VS Code start it automatically) or in a browser via `flutter widget-preview start` (`--web-server` to serve without launching Chrome). It works inside a pub workspace. In 3.41 the API is marked "not stable and **will change**", so keep previews in the kit, where one person can update them after a Flutter upgrade.

```dart
// packages/design_system/lib/src/previews/kit_preview.dart
import 'package:acme_ui/src/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/widget_previews.dart';

/// One annotation = the component in light and dark with the real app theme.
final class KitPreview extends MultiPreview {
  const KitPreview();

  @override
  List<Preview> get previews => const [
        Preview(name: 'Light', brightness: Brightness.light, theme: kitPreviewTheme),
        Preview(name: 'Dark', brightness: Brightness.dark, theme: kitPreviewTheme),
        Preview(name: 'Light, 200% text', textScaleFactor: 2, theme: kitPreviewTheme),
      ];
}

/// Preview callbacks must be public, top-level or static, and referenced as constants.
PreviewThemeData kitPreviewTheme() =>
    PreviewThemeData(materialLight: AppTheme.light(), materialDark: AppTheme.dark());
```

Verified on 3.41.9: `flutter widget-preview start --web-server` in `packages/design_system` reported "Found 1 preview" for the `@KitPreview()` function above. Rules (from the 3.41 SDK source and docs):
- `@Preview` goes on **public** top-level functions, static methods, or widget constructors/factories with no required arguments. They return a `Widget` or `WidgetBuilder`.
- All annotation arguments are constants. Callbacks (`theme`, `wrapper`, `localizations`) are public top-level or static functions.
- Parameters: `group`, `name`, `size`, `textScaleFactor`, `wrapper` (to inject an `InheritedWidget` or similar), `theme` (`PreviewThemeData` with Material and Cupertino light/dark), `brightness`, `localizations` (`PreviewLocalizationsData`).
- Previews run on the web: plugins, `dart:io` and `dart:ffi` throw when called. Kit widgets don't use them (principle 6), which is one more reason to keep them pure.
- Assets need package paths: `packages/acme_ui/assets/x.png`.
- `flutter/widget_previews.dart` is a normal Flutter library. Preview functions are ordinary public code in the package, so keep them small and free of test-only dependencies.

## Widgetbook catalog (when designers or QA need it)

Previews serve developers in the IDE. A widgetbook app serves designers, QA and product. It's a deployable web catalog with knobs, themes, text-scale and device addons. Add it when non-developers review components. It's a separate workspace member that depends only on the kit.

```yaml
# apps/widgetbook/pubspec.yaml
name: acme_widgetbook
publish_to: none
resolution: workspace

environment:
  sdk: ^3.11.0
  flutter: ">=3.41.0"

dependencies:
  acme_ui: any
  flutter:
    sdk: flutter
  widgetbook: ^3.23.0              # 3.24+ needs Flutter 3.44
  widgetbook_annotation: ^3.11.0

dev_dependencies:
  build_runner: ^2.15.0
  widgetbook_generator: ^3.24.0

flutter:
  uses-material-design: true
```

```dart
// apps/widgetbook/lib/main.dart
import 'package:acme_ui/acme_ui.dart';
import 'package:acme_widgetbook/main.directories.g.dart';
import 'package:flutter/material.dart';
import 'package:widgetbook/widgetbook.dart';
import 'package:widgetbook_annotation/widgetbook_annotation.dart' as widgetbook;

void main() => runApp(const WidgetbookApp());

@widgetbook.App()
class WidgetbookApp extends StatelessWidget {
  const WidgetbookApp({super.key});

  @override
  Widget build(BuildContext context) => Widgetbook.material(
        directories: directories, // generated from @UseCase annotations
        addons: [
          MaterialThemeAddon(
            themes: [
              WidgetbookTheme(name: 'Light', data: AppTheme.light()),
              WidgetbookTheme(name: 'Dark', data: AppTheme.dark()),
            ],
          ),
          TextScaleAddon(), // 0.5–2.0 by default
          AlignmentAddon(),
        ],
      );
}
```

```dart
// apps/widgetbook/lib/use_cases/app_button.dart
import 'package:acme_ui/acme_ui.dart';
import 'package:flutter/material.dart';
import 'package:widgetbook/widgetbook.dart';
import 'package:widgetbook_annotation/widgetbook_annotation.dart' as widgetbook;

@widgetbook.UseCase(name: 'Playground', type: AppButton)
Widget appButtonPlayground(BuildContext context) => AppButton(
      label: context.knobs.string(label: 'Label', initialValue: 'Save'),
      variant: context.knobs.object.dropdown(
        label: 'Variant',
        options: AppButtonVariant.values,
        labelBuilder: (v) => v.name,
      ),
      isLoading: context.knobs.boolean(label: 'Loading'),
      onPressed: context.knobs.boolean(label: 'Enabled', initialValue: true) ? () {} : null,
    );

@widgetbook.UseCase(name: 'With icon', type: AppButton)
Widget appButtonWithIcon(BuildContext context) =>
    AppButton.primary(label: 'Add', leading: const Icon(Icons.add), onPressed: () {});
```

Generate `main.directories.g.dart` with `dart run build_runner build -d` in `apps/widgetbook` (or `melos run generate`). Deploy with `flutter build web` to internal hosting. `context.knobs.list` is deprecated, so use `context.knobs.object.dropdown`.

Previews or widgetbook? Start with previews (zero setup, in the IDE). Add widgetbook when someone outside engineering needs to browse the kit. Keep both thin: they show components, they don't test them. Tests and goldens do that.

## Kit review checklist

- Public API: required data first, `onPressed: null` = disabled, variants as an enum + named constructors, slots instead of a pile of optional styling params.
- No `Colors.`, `Color(0x…)`, `TextStyle(fontSize:)`, literal paddings. Only tokens and scheme roles.
- No imports of bloc, repositories, `locator`, l10n, analytics or `go_router` in `acme_ui`.
- Semantics: label survives loading/icon-only states, 48 dp targets, works at 200% text.
- Widget test, light and dark goldens, a `@KitPreview()` (and a use case if widgetbook exists).
- Exported from `acme_ui.dart`. Renamed or removed APIs go through `@Deprecated` first.
