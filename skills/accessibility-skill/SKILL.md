---
name: accessibility-skill
description: Accessibility (a11y) for Flutter apps (3.41). Covers screen readers (TalkBack/VoiceOver) and the semantics tree (labels, roles, states, MergeSemantics/ExcludeSemantics pitfalls), tap target sizes, text scaling up to 200% without overflow, contrast, focus and keyboard navigation, reduced motion, announcements (SemanticsService.sendAnnouncement), accessible forms and errors, and automated checks with meetsGuideline/matchesSemantics. Use when building or reviewing UI for accessibility, fixing screen reader issues, adding Semantics, handling large fonts, or writing accessibility tests. Trigger on accessibility, a11y, Semantics, screen reader, TalkBack, VoiceOver, textScaler, tap target, contrast, meetsGuideline.
---

# Accessibility

Everything here is plain Flutter and works with any state management. Widgets that take data plus callbacks are the easiest to test this way. Accessibility is part of "done" for every widget, not a later pass.

## Rules

1. **Prefer Material widgets.** `IconButton`, `ListTile`, `Checkbox`, `Switch`, `TextField` and `FilledButton` already expose the right role, state and actions. Building a tappable with `GestureDetector` + `Icon` produces a node with no label and usually a target that's too small (tested: it fails both guidelines).
2. **Every interactive element has a name.**
   - `IconButton(tooltip: ...)`: the tooltip is its semantics name.
   - `Image(semanticLabel: ...)` for meaningful images, `excludeFromSemantics: true` for decorative ones.
   - Custom controls use `Semantics(button: true, label: ..., onTap: ...)`.

   Labels come from l10n, describe the purpose ("Delete Buy milk", not "trash icon"), and don't repeat the role ("button").
3. **Merge carefully.** `MergeSemantics` (and `CheckboxListTile`/`SwitchListTile` with an interactive `secondary`) collapses everything into **one** node with **one** tap action. A second button inside becomes unreachable for screen reader users (verified with a semantics dump). For a row with a secondary action:
   - make the row one checkable or tappable node,
   - keep the secondary action as its own button,
   - and wrap purely visual duplicates in `ExcludeSemantics`.
4. **`excludeSemantics: true` drops the children's actions too.** When you use it, declare `onTap`/`onLongPress` on that `Semantics` (verified: without it, the tap action disappears).
5. **Tap targets are at least 48×48 dp** (Android, and the Material default), and 44×44 for iOS. Small icons get padding or a `SizedBox` of 48, not a bigger glyph. `MaterialTapTargetSize.padded` is the default, so don't shrink it globally.
6. **Text scales up to at least 200%** without clipping or overflow.
   - No fixed heights on text containers.
   - Use `maxLines` + `overflow` only where truncation is acceptable, and let rows wrap (`Wrap`, or a `Flex` that switches to vertical at large scales).
   - Never pin `textScaler` to 1 globally. If a specific dense widget can't grow, use `MediaQuery.withClampedTextScaling(maxScaleFactor: ...)` locally, as a last resort.
7. **Contrast is at least 4.5:1** for text (3:1 for large text and icons). Never use color as the only signal: pair it with an icon, text or a pattern (done = check icon plus color).
8. **State changes are perceivable.**
   - Snackbars and dialogs announce themselves.
   - For results that appear without a focus change (search results count, "synced"), call `SemanticsService.sendAnnouncement(View.of(context), message, textDirection)`. `SemanticsService.announce` is deprecated since 3.35 (it doesn't support multiple windows).
   - Use `Semantics(liveRegion: true)` for status text that updates in place.
9. **Reading order matches visual order.** Flutter follows the widget tree. Fix order with layout first, and only then with `Semantics(sortKey: OrdinalSortKey(...))`. Group related controls with `FocusTraversalGroup`.
10. **Keyboard and switch access:** every action is reachable with Tab/Enter and Space. Focus is visible (the Material focus highlight, not removed). Dialogs trap focus, and closing one returns focus.
11. **Respect "reduce motion":** when `MediaQuery.disableAnimationsOf(context)` is set, skip or shorten non-essential animations. Also check `boldTextOf` and `highContrastOf` where relevant.
12. **Forms:**
    - Use `InputDecoration.labelText` (persistent), not only `hintText` (it disappears).
    - Show errors through `errorText`, which is announced.
    - Set `autofillHints` and `keyboardType`/`textInputAction`.
    - Required fields are marked in the label text, not only with an asterisk color.
13. **Test it** (automated checks below) and do a manual pass with TalkBack and VoiceOver on new flows. Automated checks only catch part of the problems. The screen reader catches the rest: order, wording, unreachable actions.

## Patterns

```dart
/// A row with a primary action (toggle) and a secondary one (delete).
///
/// Don't wrap it in MergeSemantics (or use CheckboxListTile with a button in `secondary`):
/// merging collapses the delete button into the row's single tap action, so screen reader
/// users can't reach it. Instead the row is one checkable node and delete stays its own button.
class AccessibleTodoTile extends StatelessWidget {
  const AccessibleTodoTile({super.key, required this.todo, required this.onToggled, required this.onDeleted});
  final Todo todo;
  final ValueChanged<Todo> onToggled;
  final ValueChanged<Todo> onDeleted;

  @override
  Widget build(BuildContext context) => Semantics(
        checked: todo.done,
        child: ListTile(
          // Visual only: the row carries the checked state and the tap action.
          leading: ExcludeSemantics(child: Checkbox(value: todo.done, onChanged: (_) => onToggled(todo))),
          title: Text(todo.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          onTap: () => onToggled(todo),
          trailing: IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete ${todo.title}', // its semantics label; use l10n in real code
            onPressed: () => onDeleted(todo),
          ),
        ),
      );
}
```

```dart
/// A custom tappable that isn't a Material button: give it a role, a label and a size.
class RatingStar extends StatelessWidget {
  const RatingStar({super.key, required this.value, required this.selected, required this.onSelected});
  final int value;
  final bool selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) => Semantics(
        button: true,
        selected: selected,
        label: '$value stars',
        // excludeSemantics drops the children's nodes, including InkResponse's tap action,
        // so the action is declared here.
        onTap: () => onSelected(value),
        excludeSemantics: true,
        child: InkResponse(
          onTap: () => onSelected(value),
          child: SizedBox.square(
            dimension: 48, // minimum tap target
            child: Icon(selected ? Icons.star : Icons.star_border),
          ),
        ),
      );
}
```

```dart
/// Announce results that appear without focus moving (search results, background sync).
void announce(BuildContext context, String message) => SemanticsService.sendAnnouncement(
      View.of(context),
      message,
      Directionality.of(context),
    );

/// Respect "reduce motion".
Duration motion(BuildContext context, Duration normal) =>
    MediaQuery.disableAnimationsOf(context) ? Duration.zero : normal;
```

## Tests

```dart
Widget _app(Widget child, {double textScale = 1}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
        // Centered: tap-target guidelines skip nodes touching the screen edge.
        child: Scaffold(body: Center(child: SizedBox(width: 360, child: child))),
      ),
    );

void main() {
  const todo = Todo(id: '1', title: 'Buy milk', done: true);

  testWidgets('todo tile meets the guidelines', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_app(AccessibleTodoTile(todo: todo, onToggled: (_) {}, onDeleted: (_) {})));
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    await expectLater(tester, meetsGuideline(textContrastGuideline));
    expect(
      tester.getSemantics(find.byType(ListTile)),
      matchesSemantics(
        label: 'Buy milk',
        isButton: true,
        hasCheckedState: true,
        isChecked: true,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
        hasEnabledState: true,
        isEnabled: true,
        hasSelectedState: true,
        children: [
          matchesSemantics(
            tooltip: 'Delete Buy milk',
            isButton: true,
            hasTapAction: true,
            hasFocusAction: true,
            isFocusable: true,
            hasEnabledState: true,
            isEnabled: true,
          ),
        ],
      ),
    );
    handle.dispose();
  });

  testWidgets('custom star has role, label, state and size', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_app(RatingStar(value: 4, selected: true, onSelected: (_) {})));
    expect(
      tester.getSemantics(find.byType(RatingStar)),
      isSemantics(label: '4 stars', isButton: true, isSelected: true, hasTapAction: true),
    );
    await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    handle.dispose();
  });

  testWidgets('a bare GestureDetector icon fails', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_app(BadRatingStar(onTap: () {})));
    // Async matchers can't be negated with isNot: evaluate the guidelines directly.
    expect((await androidTapTargetGuideline.evaluate(tester)).passed, isFalse); // 20 px tall
    expect((await labeledTapTargetGuideline.evaluate(tester)).passed, isFalse); // no label
    handle.dispose();
  });

  testWidgets('survives 2x text without overflow', (tester) async {
    await tester.pumpWidget(_app(
      AccessibleTodoTile(
        todo: const Todo(id: '1', title: 'A very long todo title that wraps across lines', done: false),
        onToggled: (_) {},
        onDeleted: (_) {},
      ),
      textScale: 2,
    ));
    expect(tester.takeException(), isNull);
  });
}
```

- `tester.ensureSemantics()` is required before semantics assertions. Dispose the handle at the end.
- The guidelines: `androidTapTargetGuideline`, `iOSTapTargetGuideline`, `labeledTapTargetGuideline`, `textContrastGuideline`. They **skip nodes touching the screen edge**, so center the widget under test (as `_app` does).
- **Async matchers can't be negated.** `expectLater(tester, isNot(meetsGuideline(...)))` doesn't work. Evaluate directly: `(await guideline.evaluate(tester)).passed`.
- `matchesSemantics` is exact (every flag and action must be listed). `isSemantics` checks only what you pass. Use it for "has role, label and tap". `containsSemantics` is deprecated since 3.40; use `isSemantics` instead.
- Run the guideline checks on every screen test, in light and dark themes, and at text scale 2.0.

## Review checklist

- `GestureDetector`/`InkWell` + `Icon` without `Semantics` or a size.
- `IconButton` without `tooltip`. Images without `semanticLabel` or `excludeFromSemantics`.
- `MergeSemantics` or `CheckboxListTile` hiding a second button.
- `excludeSemantics: true` without re-declaring the actions.
- Fixed `height` on text, `textScaler: TextScaler.noScaling` or `linear(1)` app-wide.
- Color-only status. Contrast below 4.5:1.
- Hint-only text fields. Errors shown only as red borders.
- Hardcoded English semantics labels.
- Animations ignoring `disableAnimationsOf`.

Optional, if installed: `theming-skill` (contrast-checked color pairs), `animation-skill` (reduce motion in custom animations).
