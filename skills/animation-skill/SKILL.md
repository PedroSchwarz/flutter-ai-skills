---
name: animation-skill
description: Custom and explicit animations in Flutter (3.41). Covers choosing implicit vs explicit vs package/asset animations, AnimationController lifecycle (TickerProvider mixins, dispose, didUpdateWidget, no controllers in build), composing with CurvedAnimation/Interval/TweenSequence, staggered entrances, state-triggered effects (shake on error) driven from bloc or Riverpod state through the screen, gesture-driven motion with spring physics and fling velocity, repeating indicators, go_router custom page transitions and Hero, reduce-motion support, repaint cost, and widget tests that step through animations. Use when building or reviewing any custom animation, AnimationController, Tween, Transition widget, page transition, Hero, drag/fling physics, or animation tests. Trigger on AnimationController, Animation, Tween, CurvedAnimation, Interval, AnimatedBuilder, TickerProviderStateMixin, SpringSimulation, CustomTransitionPage, Hero, flutter_animate, Rive, Lottie.
---

# Custom animations

Animations here are plain Flutter and work with any state management. The state-triggered pattern shows a bloc version and a Riverpod version. Read existing animation code first and **match its conventions** (e.g. if the project uses `flutter_animate`, keep using it).

## Choose the cheapest tool that works

| Need | Use |
|---|---|
| A property changes to a new value (size, color, padding, alignment, opacity) | **Implicit:** `AnimatedContainer`, `AnimatedOpacity`, `AnimatedAlign`, `AnimatedPadding`, `AnimatedDefaultTextStyle` |
| A one-off tween with no built-in widget | `TweenAnimationBuilder` |
| Swap one widget for another | `AnimatedSwitcher` (give children distinct `key`s), `AnimatedCrossFade` |
| Lists gaining or losing items | `AnimatedList` / `SliverAnimatedList` |
| Repeating, sequenced/staggered, triggered on demand, reversible mid-way, gesture-driven or physics | **Explicit:** `AnimationController` + `*Transition` / `AnimatedBuilder` |
| Shared element between routes | `Hero` |
| Route change | go_router `CustomTransitionPage` |
| Many declarative effects (fade + slide + shimmer chains) | `flutter_animate: ^4.5.2`, if the project accepts the dependency |
| Designer-made vector animation, or interactive state machines | Rive (`rive: ^0.14.11`) for interactivity, Lottie (`lottie: ^3.6.1`, needs Flutter ≥ 3.41) for After Effects exports |

Explicit animations are for the cases in that one row. Reaching for `AnimationController` to fade a widget on a state change is overkill: use `AnimatedOpacity`.

## Rules

1. **Controllers live in `State`, with the matching mixin:** `SingleTickerProviderStateMixin` for one controller, `TickerProviderStateMixin` for several. Create the controller in `initState` (or as a `late final` field initializer), **never in `build()`**.
2. **Always `dispose()` the controller**, before `super.dispose()`. A widget removed mid-animation without it throws "disposed with an active Ticker" in tests (verified), and leaks in production.
3. **React to new inputs in `didUpdateWidget`.**
   - Compare `widget.x` with `oldWidget.x`.
   - Update `controller.duration` when the duration input changes.
   - Start, stop or repeat when a trigger or flag changes.

   Without this, a parent changing a parameter has no effect.
4. **`MediaQuery` isn't available in `initState`.** Read `MediaQuery.disableAnimationsOf(context)` in `didChangeDependencies`, `didUpdateWidget` or `build`.
5. **Respect reduce motion.** When it's set:
   - entrance effects jump to the end (`controller.value = 1`),
   - decorative effects (shake, pulse) don't run,
   - page transitions return the child directly.

   Information must never depend on an animation.
6. **Rebuild as little as possible per tick.**
   - Use the `*Transition` widgets (`FadeTransition`, `SlideTransition`, `ScaleTransition`, `RotationTransition`, `SizeTransition`), or `AnimatedBuilder` with a prebuilt `child`.
   - Never call `setState` inside `addListener` to animate.
   - Wrap continuously running animations in a `RepaintBoundary`, so they don't repaint the rest of the screen.
7. **Compose, don't multiply controllers.** One controller plus `CurvedAnimation(parent:, curve: Interval(start, end, curve:))` per element drives a staggered sequence. Use `TweenSequence` for multi-phase values. Several controllers are only for independent timelines.
8. **Curves give character:**
   - `easeOutCubic` for entrances, `easeIn` for exits, `easeInOut` for loops.
   - Linear only for progress or rotation.
   - Use durations of 150–300 ms for UI feedback and 300–500 ms for larger moves. Anything longer feels sluggish.
9. **Gestures drive the controller directly**, then hand off to physics.
   - Use `AnimationController.unbounded` when the value is pixels.
   - Call `controller.stop()` when a new drag starts (so the user can catch a moving element).
   - On release, call `animateWith(SpringSimulation(spring, current, target, velocity))` with the **release velocity**, so it doesn't feel like hitting a wall.
10. **Repeating animations run only while needed.** `repeat()` when active, `stop()` when not, and never leave a hidden indicator spinning. `pumpAndSettle` can't finish while one runs (see Tests).
11. **State-triggered effects are UI state.**
    - The screen listens to its state holder (a `BlocListener`, `ref.listen`, a `ValueListenable` listener) and turns a state transition into a UI-only value (e.g. `_failedAttempts++`).
    - It passes that value to an effect widget that owns its controller and reacts in `didUpdateWidget`.
    - Business state never knows about animations. Child widgets never see the state holder or a controller. An effect that must stay coordinated across siblings is driven by one Page-owned controller, passed down as `Animation<double>`.
12. **Await an animation's `TickerFuture`** (`await controller.forward()`) before a follow-up action, and check `mounted` after the await before using `context` or calling callbacks.

## Patterns

### Effect triggered by state (shake on error)

```dart
/// Shakes its child horizontally every time [trigger] changes.
///
/// The parent never touches the controller: it passes a value (e.g. a failure
/// counter from bloc state) and the widget reacts in didUpdateWidget.
class Shake extends StatefulWidget {
  const Shake({
    super.key,
    required this.trigger,
    required this.child,
    this.duration = const Duration(milliseconds: 450),
    this.distance = 8,
  });

  final Object? trigger;
  final Widget child;
  final Duration duration;
  final double distance;

  @override
  State<Shake> createState() => _ShakeState();
}

class _ShakeState extends State<Shake> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this, duration: widget.duration);

  @override
  void didUpdateWidget(Shake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != oldWidget.duration) _controller.duration = widget.duration;
    if (widget.trigger != oldWidget.trigger) {
      if (MediaQuery.disableAnimationsOf(context)) return; // reduce motion: the error text is enough
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _controller,
        child: widget.child, // built once, not on every tick
        builder: (context, child) {
          // 3 decaying oscillations
          final t = _controller.value;
          final dx = math.sin(t * math.pi * 6) * widget.distance * (1 - t);
          return Transform.translate(offset: Offset(dx, 0), child: child);
        },
      );
}
```

With bloc, the Page turns state into the trigger:

```dart
class _LoginPageState extends State<LoginPage> {
  int _failedAttempts = 0; // UI-only: drives the shake, not business state

  @override
  Widget build(BuildContext context) => BlocListener<LoginCubit, LoginState>(
        bloc: widget.cubit,
        listenWhen: (previous, current) => current is LoginStateFailure,
        listener: (_, _) => setState(() => _failedAttempts++),
        child: Scaffold(
          body: Shake(
            trigger: _failedAttempts,
            child: LoginForm(onSubmitted: (email, password) => widget.cubit.submit(email: email, password: password)),
          ),
        ),
      );
}
```

`LoginState` is a sealed union (`idle` / `submitting` / `failure`), so every new `LoginStateFailure` (each one follows a `submitting`) shakes the form again.

With Riverpod, `ref.listen` does the same:

```dart
// animation trigger from Riverpod
enum SubmitStatus { idle, failure }

final submitStatusProvider = NotifierProvider<SubmitStatusNotifier, SubmitStatus>(SubmitStatusNotifier.new);

class SubmitStatusNotifier extends Notifier<SubmitStatus> {
  @override
  SubmitStatus build() => SubmitStatus.idle;
  void fail() => state = SubmitStatus.failure;
}

class ShakeOnFailure extends ConsumerStatefulWidget {
  const ShakeOnFailure({super.key, required this.child});
  final Widget child;
  @override
  ConsumerState<ShakeOnFailure> createState() => _ShakeOnFailureState();
}

class _ShakeOnFailureState extends ConsumerState<ShakeOnFailure> {
  int _failures = 0;
  @override
  Widget build(BuildContext context) {
    ref.listen(submitStatusProvider, (_, next) {
      if (next == SubmitStatus.failure) setState(() => _failures++);
    });
    return Shake(trigger: _failures, child: widget.child);
  }
}
```

### Staggered entrance (one controller, Intervals)

```dart
/// Fades and slides items in one after another, once, when first shown.
class StaggeredEntrance extends StatefulWidget {
  const StaggeredEntrance({super.key, required this.children, this.itemDelay = const Duration(milliseconds: 60)});

  final List<Widget> children;
  final Duration itemDelay;

  @override
  State<StaggeredEntrance> createState() => _StaggeredEntranceState();
}

class _StaggeredEntranceState extends State<StaggeredEntrance> with SingleTickerProviderStateMixin {
  static const _itemDuration = Duration(milliseconds: 300);
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    final total = _itemDuration + widget.itemDelay * (widget.children.length - 1).clamp(0, 1 << 20);
    _controller = AnimationController(vsync: this, duration: total);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // MediaQuery isn't available in initState; start here, once.
    if (_controller.isDismissed) {
      MediaQuery.disableAnimationsOf(context) ? _controller.value = 1 : _controller.forward();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Animation<double> _itemAnimation(int index) {
    final total = _controller.duration!.inMicroseconds;
    final start = (widget.itemDelay * index).inMicroseconds / total;
    final end = (widget.itemDelay * index + _itemDuration).inMicroseconds / total;
    return CurvedAnimation(
      parent: _controller,
      curve: Interval(start.clamp(0, 1), end.clamp(0, 1), curve: Curves.easeOutCubic),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, child) in widget.children.indexed)
            FadeTransition(
              opacity: _itemAnimation(i),
              child: SlideTransition(
                position: Tween(begin: const Offset(0, 0.15), end: Offset.zero).animate(_itemAnimation(i)),
                child: child,
              ),
            ),
        ],
      );
}
```

### Gesture + spring physics

```dart
/// Drag horizontally; release past the threshold (or fling) to dismiss, otherwise spring back.
class SwipeCard extends StatefulWidget {
  const SwipeCard({super.key, required this.child, required this.onDismissed});

  final Widget child;
  final VoidCallback onDismissed;

  @override
  State<SwipeCard> createState() => _SwipeCardState();
}

class _SwipeCardState extends State<SwipeCard> with SingleTickerProviderStateMixin {
  // Unbounded: the value is the horizontal offset in logical pixels, not 0..1.
  late final AnimationController _x = AnimationController.unbounded(vsync: this);
  static const _spring = SpringDescription(mass: 1, stiffness: 500, damping: 30);

  @override
  void dispose() {
    _x.dispose();
    super.dispose();
  }

  void _onDragUpdate(DragUpdateDetails details) {
    _x.stop(); // grab a card that's still springing
    _x.value += details.delta.dx;
  }

  Future<void> _onDragEnd(DragEndDetails details) async {
    final width = context.size!.width;
    final velocity = details.velocity.pixelsPerSecond.dx;
    final dismiss = _x.value.abs() > width * 0.4 || velocity.abs() > 1000;
    if (!dismiss) {
      // Spring back, carrying the release velocity so it doesn't feel like it hit a wall.
      await _x.animateWith(SpringSimulation(_spring, _x.value, 0, velocity));
      return;
    }
    final target = (_x.value + velocity * 0.1).sign * width * 1.5;
    await _x.animateWith(SpringSimulation(_spring, _x.value, target, velocity));
    if (mounted) widget.onDismissed();
  }

  @override
  Widget build(BuildContext context) => GestureDetector(
        onHorizontalDragUpdate: _onDragUpdate,
        onHorizontalDragEnd: _onDragEnd,
        child: AnimatedBuilder(
          animation: _x,
          child: widget.child,
          builder: (context, child) => Transform.translate(
            offset: Offset(_x.value, 0),
            child: Transform.rotate(angle: _x.value / 2000, child: child),
          ),
        ),
      );
}
```

### Repeating indicator that stops when inactive

```dart
/// A repeating "live" indicator. Repeats only while [active].
class PulseDot extends StatefulWidget {
  const PulseDot({super.key, required this.active, required this.color});
  final bool active;
  final Color color;

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
  late final Animation<double> _scale = Tween(begin: 0.8, end: 1.2)
      .animate(CurvedAnimation(parent: _controller, curve: Curves.easeInOut));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PulseDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active != oldWidget.active) _sync();
  }

  void _sync() {
    final animate = widget.active && !MediaQuery.disableAnimationsOf(context);
    if (animate && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!animate) {
      _controller.stop();
      _controller.value = 0.5; // rest at the middle size
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RepaintBoundary(
        child: ScaleTransition(
          scale: _scale,
          child: DecoratedBox(
            decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
            child: const SizedBox.square(dimension: 12),
          ),
        ),
      );
}
```

### go_router page transition

```dart
/// Fade-through page transition for go_router routes.
CustomTransitionPage<void> fadeThroughPage({required LocalKey key, required Widget child}) =>
    CustomTransitionPage<void>(
      key: key,
      child: child,
      transitionDuration: const Duration(milliseconds: 300),
      reverseTransitionDuration: const Duration(milliseconds: 250),
      transitionsBuilder: (context, animation, secondaryAnimation, child) {
        if (MediaQuery.disableAnimationsOf(context)) return child;
        return FadeTransition(
          opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
          child: FadeTransition(
            opacity: Tween<double>(begin: 1, end: 0)
                .animate(CurvedAnimation(parent: secondaryAnimation, curve: Curves.easeIn)),
            child: child,
          ),
        );
      },
    );

final detailsRoute = GoRoute(
  name: DetailsPage.routeName,
  path: DetailsPage.routePath,
  pageBuilder: (context, state) {
    final id = state.pathParameters['id']!;
    return fadeThroughPage(key: state.pageKey, child: DetailsPage(key: ValueKey(id), id: id));
  },
);
```

`CustomTransitionPage` takes `key: state.pageKey`, so go_router can tell pages apart. `secondaryAnimation` animates the page that's being covered. Use it for fade-through and shared-axis effects. For platform-default transitions, keep `MaterialPage` (or set `pageTransitionsTheme` in the theme) instead of custom pages everywhere.

### Hero

- The same `tag` on both routes, unique within each route (e.g. `'todo-${todo.id}'`). Duplicate tags on one screen throw.
- Wrap flying `Text` in `Material(type: MaterialType.transparency)`, or it renders with the yellow-underline fallback style during the flight.
- Heroes work across go_router routes on the same navigator. Test transitions across a `ShellRoute`'s nested navigator explicitly.
- Keep the hero child cheap (an image or a shape), and use `flightShuttleBuilder` when the two ends differ.

## Tests

See `references/testing.md`: stepping time with `pump(duration)`, asserting mid-animation values, reduce motion, gestures and flings, repeating animations versus `pumpAndSettle`, route transitions, and the leak check.

## Review checklist

- `AnimationController` created in `build()`, or never disposed.
- Inputs ignored after the first build (no `didUpdateWidget`).
- `MediaQuery` read in `initState`.
- `setState` in an animation listener. `AnimatedBuilder` without `child` around a big subtree.
- Several controllers for one sequence (use `Interval`s).
- `repeat()` never stopped, or running while off-screen.
- A drag that ignores release velocity, or can't be grabbed mid-animation (missing `stop()`).
- No reduce-motion handling.
- `context` or callbacks used after `await controller.forward()` without a `mounted` check.
- An explicit controller where an implicit `Animated*` widget would do.

Optional, if installed: `performance-skill` (repaint and rebuild cost), `accessibility-skill` (reduce motion and other settings), `bloc-skill` (Page-owned blocs).
