# Testing blocs and cubits

Stack: `bloc_test` (`blocTest`, `MockBloc`, `MockCubit`, `whenListen`) + `mocktail`. Test files mirror `lib/`: `test/features/todos/presentation/bloc/todos_bloc_test.dart`.

## Bloc unit tests

```dart
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

// TodosRepository is a concrete class; Dart's implicit interface makes it mockable.
class _MockTodosRepository extends Mock implements TodosRepository {}

void main() {
  late TodosRepository repository;
  const todos = [Todo(id: '1', title: 'a', done: false)];

  setUp(() => repository = _MockTodosRepository());

  TodosBloc buildBloc() => TodosBloc(repository: repository);

  test('initial state', () {
    expect(buildBloc().state, const TodosState());
  });

  group('TodosFetchRequested', () {
    blocTest<TodosBloc, TodosState>(
      'emits [loading, success] when fetch succeeds',
      setUp: () => when(() => repository.fetchTodos()).thenAnswer((_) async => todos),
      build: buildBloc,
      act: (bloc) => bloc.add(const TodosFetchRequested()),
      expect: () => const [
        TodosState(status: TodosStatus.loading),
        TodosState(status: TodosStatus.success, todos: todos),
      ],
      verify: (_) => verify(() => repository.fetchTodos()).called(1),
    );

    blocTest<TodosBloc, TodosState>(
      'emits [loading, failure] and reports the error when fetch throws',
      setUp: () => when(() => repository.fetchTodos())
          .thenThrow(const TodosException(TodosFailure.network)),
      build: buildBloc,
      act: (bloc) => bloc.add(const TodosFetchRequested()),
      expect: () => const [
        TodosState(status: TodosStatus.loading),
        TodosState(status: TodosStatus.failure, failure: TodosFailure.network),
      ],
      errors: () => [isA<TodosException>()],
    );

    blocTest<TodosBloc, TodosState>(
      'drops concurrent fetches (droppable)',
      // The fetch must still be in flight when the 2nd event arrives;
      // an instantly-resolving mock would finish first and nothing is dropped.
      setUp: () => when(() => repository.fetchTodos()).thenAnswer(
        (_) => Future.delayed(const Duration(milliseconds: 10), () => todos),
      ),
      build: buildBloc,
      act: (bloc) => bloc
        ..add(const TodosFetchRequested())
        ..add(const TodosFetchRequested()),
      wait: const Duration(milliseconds: 20),
      expect: () => const [
        TodosState(status: TodosStatus.loading),
        TodosState(status: TodosStatus.success, todos: todos),
      ],
      verify: (_) => verify(() => repository.fetchTodos()).called(1),
    );
  });

  group('TodoToggled', () {
    blocTest<TodosBloc, TodosState>(
      'rolls back the optimistic update on failure',
      setUp: () => when(() => repository.toggle(any()))
          .thenThrow(const TodosException(TodosFailure.network)),
      build: buildBloc,
      seed: () => const TodosState(status: TodosStatus.success, todos: todos),
      act: (bloc) => bloc.add(const TodoToggled('1')),
      expect: () => [
        TodosState(status: TodosStatus.success, todos: [todos.first.copyWith(done: true)]),
        const TodosState(status: TodosStatus.success, todos: todos, failure: TodosFailure.network),
      ],
      errors: () => [isA<TodosException>()],
    );
  });
}
```

Key `blocTest` parameters:
- `seed`: start from a given state.
- `act`: dispatch events / call methods.
- `wait`: let time pass before the bloc is closed, for debounce/throttle or delayed mocks (`wait: const Duration(milliseconds: 300)`). Without it, the bloc closes right after `act`, and in-flight handlers are cancelled before they emit.
- `skip`: ignore the first N emitted states.
- `expect`: exact list of states. Use matchers (`isA<Authenticated>()`, `predicate`) when values aren't stable (timestamps, generated ids).
- `errors`: errors passed to `addError`/`onError`.
- `verify`: interaction assertions.
- `tearDown`: cleanup.

**Every `addError` call must be matched in `errors:`**, otherwise the test still passes but you lose coverage of error reporting.

## Debounced events

```dart
blocTest<SearchBloc, SearchState>(
  'debounces queries and only searches the last one',
  setUp: () => when(() => repo.search('abc')).thenAnswer((_) async => results),
  build: () => SearchBloc(repository: repo),
  act: (bloc) => bloc
    ..add(const SearchQueryChanged('a'))
    ..add(const SearchQueryChanged('ab'))
    ..add(const SearchQueryChanged('abc')),
  wait: const Duration(milliseconds: 300),
  expect: () => [
    const SearchState(status: SearchStatus.loading, query: 'abc'),
    SearchState(status: SearchStatus.success, query: 'abc', results: results),
  ],
  verify: (_) {
    verify(() => repo.search('abc')).called(1);
    verifyNever(() => repo.search('a'));
  },
);
```

## Stream-driven blocs (WebSockets, repository streams)

Back the mocked stream with a controller you push to from `act`:

```dart
late StreamController<ChatMessage> messages;

setUp(() {
  messages = StreamController<ChatMessage>();
  when(() => repo.fetchHistory(any())).thenAnswer((_) async => []);
  when(() => repo.watchMessages(any())).thenAnswer((_) => messages.stream);
  when(() => repo.connectionStatus).thenAnswer((_) => const Stream.empty());
  when(() => repo.currentConnectionStatus).thenReturn(ConnectionStatus.connected);
});
tearDown(() => messages.close());

blocTest<ChatBloc, ChatState>(
  'appends live messages and dedupes the echo of a pending message',
  build: () => ChatBloc(repository: repo, roomId: 'r1'),
  act: (bloc) async {
    bloc.add(const ChatStarted());
    await Future<void>.delayed(Duration.zero); // let the subscription start
    messages
      ..add(msgA)
      ..add(msgA.copyWith(text: 'edited'));
  },
  skip: 2, // loading, success(history)
  expect: () => [
    isA<ChatState>().having((s) => s.messages, 'messages', [msgA]),
    isA<ChatState>().having((s) => s.messages.single.text, 'text', 'edited'),
  ],
);
```

Also test that closing the bloc cancels the subscription (`expect(messages.hasListener, isFalse)` after `bloc.close()`), and that a stream error produces the expected state and `errors:` entry.

## Cubit tests

The same `blocTest` API applies. Call methods in `act`. If `act` returns the method's `Future`, `blocTest` awaits it, so no `wait:` is needed for cubit calls.

```dart
group('TodosCubit', () {
  TodosCubit buildCubit() => TodosCubit(repository: repository);

  blocTest<TodosCubit, TodosState>(
    'load emits [loading, success]',
    setUp: () => when(() => repository.fetchTodos()).thenAnswer((_) async => todos),
    build: buildCubit,
    act: (cubit) => cubit.load(),
    expect: () => const [
      TodosState(status: TodosStatus.loading),
      TodosState(status: TodosStatus.success, todos: todos),
    ],
  );

  blocTest<TodosCubit, TodosState>(
    'load ignores calls while already loading',
    setUp: () => when(() => repository.fetchTodos()).thenAnswer((_) async => todos),
    build: buildCubit,
    act: (cubit) => Future.wait([cubit.load(), cubit.load()]),
    expect: () => const [
      TodosState(status: TodosStatus.loading),
      TodosState(status: TodosStatus.success, todos: todos),
    ],
    verify: (_) => verify(() => repository.fetchTodos()).called(1),
  );

  blocTest<TodosCubit, TodosState>(
    'toggle reverts only the failed item',
    setUp: () => when(() => repository.toggle(any()))
        .thenThrow(const TodosException(TodosFailure.network)),
    build: buildCubit,
    seed: () => const TodosState(status: TodosStatus.success, todos: todos),
    act: (cubit) => cubit.toggle('1'),
    expect: () => [
      TodosState(status: TodosStatus.success, todos: [todos.first.copyWith(done: true)]),
      const TodosState(status: TodosStatus.success, todos: todos, failure: TodosFailure.network),
    ],
    errors: () => [isA<TodosException>()],
  );

  test('does not emit after close (isClosed guard)', () async {
    final completer = Completer<List<Todo>>();
    when(() => repository.fetchTodos()).thenAnswer((_) => completer.future);
    final cubit = buildCubit();
    final pending = cubit.load();
    await cubit.close();
    completer.complete(todos);
    await expectLater(pending, completes); // would throw StateError without the guard
  });
});
```

For stream-driven cubits (`ChatCubit`), use the same `StreamController` setup as the stream-driven blocs above. Also test that calling `start()` twice doesn't duplicate messages (the generation guard), and that `close()` leaves `messages.hasListener` false.

### Page tests with a MockCubit

```dart
class _MockTodosCubit extends MockCubit<TodosState> implements TodosCubit {}

setUp(() {
  cubit = _MockTodosCubit();
  when(() => cubit.load()).thenAnswer((_) async {}); // stub the methods the Page calls
  locator.registerFactory<TodosCubit>(() => cubit);
});

testWidgets('loads on init', (tester) async {
  when(() => cubit.state).thenReturn(const TodosState());
  await tester.pumpWidget(const MaterialApp(home: TodosPage()));
  verify(() => cubit.load()).called(1);
});
```

Unlike `bloc.add`, cubit methods that return a `Future` must be stubbed. An unstubbed mocktail method returns `null`, which fails because the return type is `Future<void>`.

## Widget tests

Two kinds, matching the Page/widget split in ui-integration.md.

### Child widgets: no mocks needed

Child widgets take data and callbacks, so you pump them with plain values and record the callbacks:

```dart
testWidgets('TodosList calls onToggled with the todo id', (tester) async {
  String? toggled;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: TodosList(
        todos: const [Todo(id: '1', title: 'Buy milk', done: false)],
        onToggled: (id) => toggled = id,
        onRefresh: () async {},
      ),
    ),
  ));

  await tester.tap(find.text('Buy milk'));
  expect(toggled, '1');
});
```

Most UI tests should be at this level: they're fast, deterministic and don't care about bloc internals.

### Pages: MockBloc registered in the locator

The Page gets its bloc from the locator, so register a `MockBloc` as the factory the Page will resolve:

```dart
class _MockTodosBloc extends MockBloc<TodosEvent, TodosState> implements TodosBloc {}

void main() {
  late TodosBloc bloc;

  setUp(() {
    bloc = _MockTodosBloc();
    locator.registerFactory<TodosBloc>(() => bloc);
  });

  tearDown(locator.reset);

  Widget subject() => const MaterialApp(home: TodosPage());

  testWidgets('dispatches TodosFetchRequested on init', (tester) async {
    when(() => bloc.state).thenReturn(const TodosState());
    await tester.pumpWidget(subject());
    verify(() => bloc.add(const TodosFetchRequested())).called(1);
  });

  testWidgets('closes its bloc when disposed', (tester) async {
    when(() => bloc.state).thenReturn(const TodosState());
    await tester.pumpWidget(subject());
    await tester.pumpWidget(const SizedBox());
    verify(() => bloc.close()).called(1);
  });

  testWidgets('shows a spinner while loading', (tester) async {
    when(() => bloc.state).thenReturn(const TodosState(status: TodosStatus.loading));
    await tester.pumpWidget(subject());
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('shows a snackbar when a failure is emitted', (tester) async {
    whenListen(
      bloc,
      Stream.fromIterable(const [
        TodosState(status: TodosStatus.failure, failure: TodosFailure.network),
      ]),
      initialState: const TodosState(),
    );
    await tester.pumpWidget(subject());
    await tester.pump();
    expect(find.byType(SnackBar), findsOneWidget);
  });

  testWidgets('maps the retry callback to TodosFetchRequested', (tester) async {
    when(() => bloc.state).thenReturn(const TodosState(status: TodosStatus.failure));
    await tester.pumpWidget(subject());
    verify(() => bloc.add(const TodosFetchRequested())).called(1); // from initState
    await tester.tap(find.text('Retry'));
    verify(() => bloc.add(const TodosFetchRequested())).called(1); // from the tap
  });
}
```

- Page tests check the wiring: events dispatched on init, callbacks mapped to the right events, listeners reacting to transitions, and the bloc closed on dispose. Leave rendering details to the child-widget tests.
- `whenListen` stubs both `stream` and `state`, so use it whenever listeners or builders react to transitions.
- `MockBloc` already stubs `close()`, so verifying it needs no extra setup.
- mocktail's `verify` only counts calls that haven't been verified yet, which is why the retry test can verify the same event twice.
- If the app wraps pages with localizations or themes, create a `pumpApp` extension on `WidgetTester` in `test/helpers/` that adds them once.

## Testing with the locator

Blocs use constructor injection, so bloc unit tests never touch the locator. Page tests register mocks (above). For integration-style tests that use real blocs with mocked repositories:

```dart
setUp(() {
  locator
    ..registerLazySingleton<TodosRepository>(() => mockRepository)
    ..registerFactory<TodosBloc>(() => TodosBloc(repository: locator()));
});
tearDown(locator.reset);
```

Or use `locator.pushNewScope()` in `setUp` and `locator.popScope()` in `tearDown` to shadow real registrations.

## Hydrated blocs

```dart
class _MockStorage extends Mock implements Storage {}

late Storage storage;
setUp(() {
  storage = _MockStorage();
  when(() => storage.write(any(), any<dynamic>())).thenAnswer((_) async {});
  when(() => storage.read(any())).thenReturn(null);
});

test('round-trips through JSON', () {
  final cubit = ThemeCubit(storage: storage);
  final state = const ThemeState(mode: ThemeMode.dark);
  expect(cubit.fromJson(cubit.toJson(state)!), state);
});

test('restores from storage', () {
  when(() => storage.read(any())).thenReturn({'mode': 'dark', 'v': 1});
  expect(ThemeCubit(storage: storage).state.mode, ThemeMode.dark);
});
```

Also test that `fromJson` returns `null` (not throws) for malformed or old-version JSON.

## What to cover per bloc

1. Initial state.
2. Each event/method: happy path, each failure type, edge cases (empty, reached max, already loading).
3. Concurrency behavior you rely on (dropped, restarted, ordered).
4. Stream subscriptions: data, error, and cancellation on close.
5. State `copyWith`/equality (quick unit tests on the state class when it has logic).

Run with `flutter test --coverage`. Aim for full coverage on `bloc/` folders. They're pure Dart and cheap to test.
