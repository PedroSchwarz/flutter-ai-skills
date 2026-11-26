---
name: performance-skill
description: Flutter runtime performance in production apps. Covers measuring in profile mode with DevTools, the 16 ms frame budget, rebuild scoping (const, extracted widgets, BlocSelector/buildWhen), lazy lists, image decode size and caching, moving CPU work to isolates, animation/repaint costs (RepaintBoundary, transitions vs Opacity, saveLayer), startup time, app size, memory leaks, and automated performance tests with integration_test. Use when a screen janks, scrolls badly, starts slowly, uses too much memory, or when reviewing widgets for performance. Trigger on jank, dropped frames, slow, laggy, rebuilds, DevTools, profile mode, ListView, Image memory, Isolate, compute, RepaintBoundary, app size.
---

# Performance

**Measure first.** Most "optimizations" without a profile are noise. Fix the measured bottleneck, then measure again.

## Measure

1. **Profile mode on a real, low-end device:** `flutter run --profile` (`--flavor ... --dart-define-from-file=...`). Debug mode is 10x slower and meaningless for performance. Simulators and emulators lie about GPU cost.
2. **DevTools → Performance:** look at frames over budget (16.7 ms at 60 Hz, 8.3 ms at 120 Hz).
   - **UI thread** spikes are Dart code: build, layout, your logic.
   - **Raster thread** spikes are painting cost: saveLayer, clips, shadows, big images.
3. **Track Widget Rebuilds** (DevTools → Flutter Inspector / Performance) shows what rebuilds per frame. **Memory → diff snapshots** shows leaks (disposed screens whose objects survive).
4. **Impeller** is the default renderer on iOS and Android, so shader-compilation jank and SkSL warm-up are no longer things to tune. If a device misbehaves, compare with `--no-enable-impeller` before deeper work.
5. Going deeper on jank (UI vs raster classification, Impeller costs and Vulkan/OpenGL ES fallback, device tiers): `rendering-frame-budget-skill`, if installed.

## Rules

1. **Scope rebuilds to the state they use.**
   - Watch only what a widget shows. bloc: `BlocSelector` for one derived value, `buildWhen` for a coarse filter. Riverpod: a derived provider or `ref.watch(p.select(...))`. provider: `context.select`. Use several small builders instead of one around the whole screen.
   - Extract subtrees into **widget classes** (not helper methods returning widgets), so they get their own element and can be `const`.
2. **`const` everywhere it compiles** (`prefer_const_constructors` lint). A `const` subtree is skipped entirely on rebuild.
3. **Lazy lists for anything that can grow:** `ListView.builder` / `SliverList.builder` / `GridView.builder`. Never `Column(children: items.map(...))` inside a `SingleChildScrollView` for unbounded data. Give fixed-height rows `itemExtent` or `prototypeItem` (cheaper layout, better scrollbar), and give items a `ValueKey(id)`.
4. **Compute in the state holder, not in `build()`.** Sorting, grouping and filtering happen when state changes, not on every frame or rebuild.
5. **Decode images at display size.** Use `cacheWidth`/`cacheHeight` (or `ResizeImage`). A full-resolution photo in a 40 px avatar costs megabytes of GPU memory per image and causes raster jank. Use network images with caching and placeholders. `cached_network_image` 4.x needs Flutter ≥ 3.44, so use `^3.4.1` on 3.41.
6. **CPU work over ~a few ms goes to an isolate:** `Isolate.run(() => ...)`. That covers parsing big payloads you didn't get through dio (dio already decodes responses over 50 KB in the background), image processing, crypto, diffing large lists. The closure must only capture sendable data.
7. **Animations:**
   - Use `FadeTransition`/`SlideTransition`/`ScaleTransition`, or `AnimatedBuilder` with a prebuilt `child`, so the subtree isn't rebuilt every tick.
   - Avoid animating an `Opacity` widget (use `FadeTransition`, or `AnimatedOpacity` for one-shot fades).
   - Wrap continuously animating parts in a `RepaintBoundary`, so they don't repaint the rest of the screen.
   - Dispose every `AnimationController`.
8. **Expensive painting is opt-in:**
   - Avoid `saveLayer` triggers in scrolling content (`Opacity` with children, `ShaderMask`, `ColorFilter`, `Clip.antiAliasWithSaveLayer`).
   - Prefer `borderRadius` on decorations over `ClipRRect`.
   - Prefer a scheme surface color over `BackdropFilter` blur.
   - Cache shadows behind a `RepaintBoundary` if they're static.
9. **No work in `build()` that allocates heavily or blocks:** no `jsonDecode`, no `RegExp` compiling, no `DateFormat(...)` creation per item (make them `static final`), no `MediaQuery.of(context)` when `MediaQuery.sizeOf(context)` suffices (it subscribes to everything).
10. **Startup:**
    - Keep `bootstrap` to what the first frame needs: locator registration is lazy, and the database and network open on first use.
    - Defer SDK inits that aren't needed for the first screen (analytics, remote config) until after `runApp`.
    - Keep the native splash until the first meaningful frame. Measure with `flutter run --profile --trace-startup`.
11. **Memory:** every `StreamSubscription`, controller, `FocusNode`, `ScrollController` and timer is disposed. Screen-scoped state holders (blocs, notifiers) are closed or disposed with their screen. A screen that leaks once leaks every visit.
12. **App size:** `flutter build appbundle --analyze-size` / `flutter build ipa --analyze-size`. Icon fonts are tree-shaken by default (don't pass `--no-tree-shake-icons`). Compress images (WebP), and ship `--split-debug-info` + `--obfuscate` for release (observability-skill).

## Patterns

Lazy list with fixed extent and keys:

```dart
class TodoListView extends StatelessWidget {
  const TodoListView({super.key, required this.todos, required this.onToggled});
  final List<Todo> todos;
  final ValueChanged<Todo> onToggled;

  @override
  Widget build(BuildContext context) => ListView.builder(
        itemCount: todos.length,
        itemExtent: 64, // or prototypeItem: when the height is fixed but not known up front
        itemBuilder: (context, index) {
          final todo = todos[index];
          return TodoTile(key: ValueKey(todo.id), todo: todo, onToggled: onToggled);
        },
      );
}
```

Extracted, const-friendly row (the screen passes data plus callbacks):

```dart
class TodoTile extends StatelessWidget {
  const TodoTile({super.key, required this.todo, required this.onToggled});
  final Todo todo;
  final ValueChanged<Todo> onToggled;

  @override
  Widget build(BuildContext context) => ListTile(
        title: Text(todo.title),
        trailing: Checkbox(value: todo.done, onChanged: (_) => onToggled(todo)),
      );
}
```

Decode at display size:

```dart
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.url, this.size = 40});
  final String url;
  final double size;

  @override
  Widget build(BuildContext context) {
    final px = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipOval(
      child: Image.network(
        url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        cacheWidth: px, // decode a 40x40 bitmap, not the 4000x3000 original
        errorBuilder: (_, _, _) => SizedBox.square(dimension: size, child: const Icon(Icons.person)),
      ),
    );
  }
}
```

Off the UI isolate:

```dart
Future<List<Todo>> parseTodosInBackground(String body) => Isolate.run(
      () => (jsonDecode(body) as List).map((e) => Todo.fromJson(e as Map<String, dynamic>)).toList(),
    );
```

Animation without rebuilding the child:

```dart
class Pulse extends StatefulWidget {
  const Pulse({super.key, required this.child});
  final Widget child;
  @override
  State<Pulse> createState() => _PulseState();
}

class _PulseState extends State<Pulse> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, duration: const Duration(seconds: 1))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: FadeTransition(opacity: _controller, child: widget.child), // child built once
      );
}
```

Rebuild only when a derived value changes, with Riverpod or provider:

```dart
// performance: rebuild only for a derived value
final doneCountProvider = Provider.autoDispose<int>(
  (ref) => ref.watch(todosProvider).value?.where((t) => t.done).length ?? 0,
);

class DoneCount extends ConsumerWidget {
  const DoneCount({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) => Text('${ref.watch(doneCountProvider)} done');
}

class ProviderDoneCount extends StatelessWidget {
  const ProviderDoneCount({super.key});
  @override
  Widget build(BuildContext context) =>
      Text('${context.select<List<Todo>, int>((todos) => todos.where((t) => t.done).length)} done');
}
```

With bloc (verified):

```dart
  testWidgets('BlocSelector rebuilds only when the selected value changes', (tester) async {
    final cubit = _C();
    var builds = 0;
    await tester.pumpWidget(MaterialApp(
      home: BlocSelector<_C, List<Todo>, int>(
        bloc: cubit,
        selector: (s) => s.where((t) => t.done).length,
        builder: (_, count) {
          builds++;
          return Text('$count');
        },
      ),
    ));
    cubit.rename();
    await tester.pumpAndSettle();
    expect(find.text('0'), findsOneWidget);
    expect(builds, 1); // state changed, selected count didn't: no rebuild
    cubit.toggle();
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
    expect(builds, 2);
  });
```

## Automated performance tests

```dart
// integration_test/scroll_perf_test.dart
void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('todo list scrolls without jank', (tester) async {
    final todos = List.generate(2000, (i) => Todo(id: '$i', title: 'Todo $i', done: i.isEven));
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TodoListView(todos: todos, onToggled: (_) {}))));

    await binding.watchPerformance(() async {
      await tester.fling(find.byType(ListView), const Offset(0, -2000), 4000);
      await tester.pumpAndSettle();
    }, reportKey: 'todo_list_scroll');
  });
}
```

```dart
// test_driver/perf_driver.dart
import 'package:integration_test/integration_test_driver.dart';

Future<void> main() => integrationDriver();
```

```bash
flutter drive --profile --driver=test_driver/perf_driver.dart --target=integration_test/scroll_perf_test.dart
```

`watchPerformance` writes frame build/raster timings (average, 90th and 99th percentile, missed frames) to `build/integration_response_data.json` under `reportKey`. Track those numbers per release on the same device, and fail CI on a regression budget rather than an absolute number.

## Review checklist

- `Column`/`Row` + `map` for unbounded lists, missing `itemExtent`, or no keys on reorderable or animated items.
- Builders around whole Pages, or helper methods instead of widget classes.
- Sorting or filtering in `build()`, and `DateFormat`/`NumberFormat` created per item.
- Full-size image decodes in thumbnails.
- `Opacity` animated on a subtree. `ClipRRect` + `Clip.antiAliasWithSaveLayer` in list items.
- `MediaQuery.of` instead of `sizeOf`/`paddingOf`.
- Undisposed controllers or subscriptions, or blocs never closed.
- Performance judged in debug mode or on a simulator.
