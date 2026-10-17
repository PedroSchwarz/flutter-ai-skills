# Testing animations

Widget tests run on a fake clock. Nothing moves until you `pump`, so animations are deterministic.

```dart
Widget _app(Widget child, {bool reduceMotion = false}) => MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: Scaffold(body: Center(child: SizedBox(width: 300, child: child))),
      ),
    );

double _dx(WidgetTester tester, Finder f) => tester.getTopLeft(f).dx;
```

Wrapping in `MediaQuery(data: MediaQueryData(disableAnimations: ...))` lets one helper cover both normal and reduce-motion runs.

## Stepping through time

```dart
  group('Shake', () {
    testWidgets('a new trigger shakes, then comes to rest', (tester) async {
      await tester.pumpWidget(_app(const Shake(trigger: 0, child: Text('x'))));
      final rest = _dx(tester, find.text('x'));

      await tester.pumpWidget(_app(const Shake(trigger: 1, child: Text('x'))));
      await tester.pump(const Duration(milliseconds: 40)); // mid-animation
      expect(_dx(tester, find.text('x')), isNot(rest));

      await tester.pumpAndSettle();
      expect(_dx(tester, find.text('x')), rest);
    });

    testWidgets('same trigger: no animation', (tester) async {
      await tester.pumpWidget(_app(const Shake(trigger: 1, child: Text('x'))));
      await tester.pumpWidget(_app(const Shake(trigger: 1, child: Text('x'))));
      expect(tester.hasRunningAnimations, isFalse);
    });

    testWidgets('reduce motion: no animation', (tester) async {
      await tester.pumpWidget(_app(const Shake(trigger: 0, child: Text('x')), reduceMotion: true));
      await tester.pumpWidget(_app(const Shake(trigger: 1, child: Text('x')), reduceMotion: true));
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
```

- `pump(duration)` advances the clock and renders one frame. Use it to assert **mid-animation** values.
- `pumpAndSettle()` pumps until nothing is scheduled. Use it to assert the **end** state.
- `tester.hasRunningAnimations` is a quick "did anything start" check.

## Staggered sequences

```dart
  group('StaggeredEntrance', () {
    double opacity(WidgetTester tester, String text) => tester
        .widget<FadeTransition>(find.ancestor(of: find.text(text), matching: find.byType(FadeTransition)).first)
        .opacity
        .value;

    testWidgets('items appear one after another', (tester) async {
      await tester.pumpWidget(_app(const StaggeredEntrance(children: [Text('a'), Text('b'), Text('c')])));
      expect(opacity(tester, 'a'), 0);
      await tester.pump(const Duration(milliseconds: 300)); // a done, c still running
      expect(opacity(tester, 'a'), 1);
      expect(opacity(tester, 'c'), lessThan(1));
      await tester.pumpAndSettle();
      expect(opacity(tester, 'c'), 1);
    });

    testWidgets('reduce motion: everything visible at once', (tester) async {
      await tester.pumpWidget(_app(const StaggeredEntrance(children: [Text('a'), Text('b')]), reduceMotion: true));
      expect(opacity(tester, 'b'), 1);
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
```

Read the animated value from the transition widget (`FadeTransition.opacity.value`) instead of guessing pixel positions.

## Gestures and physics

```dart
  group('SwipeCard', () {
    testWidgets('short drag springs back', (tester) async {
      var dismissed = false;
      await tester.pumpWidget(_app(SwipeCard(onDismissed: () => dismissed = true, child: const SizedBox(height: 100, child: Text('card')))));
      final rest = _dx(tester, find.text('card'));
      await tester.drag(find.text('card'), const Offset(60, 0));
      await tester.pumpAndSettle();
      expect(_dx(tester, find.text('card')), moreOrLessEquals(rest, epsilon: 0.5));
      expect(dismissed, isFalse);
    });

    testWidgets('fling dismisses', (tester) async {
      var dismissed = false;
      await tester.pumpWidget(_app(SwipeCard(onDismissed: () => dismissed = true, child: const SizedBox(height: 100, child: Text('card')))));
      await tester.fling(find.text('card'), const Offset(80, 0), 2000);
      await tester.pumpAndSettle();
      expect(dismissed, isTrue);
    });
  });
```

`tester.drag` releases with zero velocity (so it tests the threshold path). `tester.fling(finder, offset, speed)` releases with velocity (so it tests the fling path).

## Repeating animations

```dart
  group('PulseDot', () {
    testWidgets('repeating animation never settles', (tester) async {
      await tester.pumpWidget(_app(const PulseDot(active: true, color: Colors.red)));
      await expectLater(() => tester.pumpAndSettle(), throwsFlutterError);
    });

    testWidgets('inactive: settles', (tester) async {
      await tester.pumpWidget(_app(const PulseDot(active: true, color: Colors.red)));
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpWidget(_app(const PulseDot(active: false, color: Colors.red)));
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    });
  });
```

`pumpAndSettle` throws (it times out) while a repeating animation runs. That's expected. For such widgets, step with `pump(duration)`, or turn the animation off (inactive state or reduce motion) in tests that need to settle.

## Route transitions

```dart
  testWidgets('go_router fade-through transition', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const Scaffold(body: Text('home'))),
        detailsRoute,
      ],
    );
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    router.goNamed(DetailsPage.routeName, pathParameters: {'id': '7'});
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    final fade = tester.widget<FadeTransition>(
      find.ancestor(of: find.text('7'), matching: find.byType(FadeTransition)).last,
    );
    expect(fade.opacity.value, inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(find.text('7'), findsOneWidget);
  });
}
```

## Leak check

```dart
  testWidgets('removing the widget mid-animation', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Shake(trigger: 0, child: Text('x'))));
    await tester.pumpWidget(const MaterialApp(home: Shake(trigger: 1, child: Text('x'))));
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
  });
}
```

Removing a widget mid-animation is the cheapest leak test. If `dispose()` doesn't dispose the controller, it fails with "was disposed with an active Ticker" (verified).

## State-triggered effects

Test them at the screen level: make the state holder fail (stub the cubit, or set the notifier's state), tap the button, `pump()` once (the listener's `setState`), then `pump(40ms)` and assert the child moved. The effect widget itself is tested in isolation by changing its `trigger`, as above.
