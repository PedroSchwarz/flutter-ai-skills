---
name: bloc-skill
description: Production-grade Bloc/Cubit state management for Flutter (flutter_bloc 9, bloc 9). Use when creating, refactoring, reviewing or testing a Bloc or Cubit; modeling states and events; modeling immutable states/events/models with Equatable or freezed; wiring dependency injection with a get_it `locator` and Page-owned blocs; handling streams, WebSockets or real-time data in a bloc; event concurrency (debounce, droppable, restartable); persisting state with hydrated_bloc; bloc-to-bloc communication; navigation/side effects from state; or writing bloc_test/mocktail tests. Trigger on mentions of bloc, cubit, flutter_bloc, BlocBuilder, BlocListener, BlocSelector, BlocProvider, emit, blocTest, or "state management" in a Flutter project.
---

# Bloc / Cubit in production Flutter

Before writing code, read the project's `pubspec.yaml` and an existing feature (if any). **Match the conventions already in the repo** (folder layout, DI style, state style, freezed vs Equatable). Use the defaults below only where the project has none.

## Package baseline (verified Oct 2026)

```yaml
dependencies:
  flutter_bloc: ^9.1.1        # BlocBuilder / BlocSelector / BlocListener
  bloc: ^9.2.1                # direct dep: bloc files import package:bloc, not flutter_bloc
  bloc_concurrency: ^0.3.0    # droppable / restartable / sequential / concurrent
  equatable: ^3.0.0           # value equality for states/events
  get_it: ^9.3.0              # service locator for repositories/services
  # optional
  freezed_annotation: ^3.1.0  # if using freezed (see below)
  json_annotation: ^4.9.0     # if models use json_serializable
  hydrated_bloc: ^11.0.0      # persisted state
  stream_transform: ^2.1.2    # debounce/throttle transformers
  web_socket_channel: ^3.0.3  # real-time

dev_dependencies:
  bloc_test: ^10.0.0
  mocktail: ^1.0.5
  bloc_lint: ^0.4.3           # include: package:bloc_lint/recommended.yaml
  # if using freezed
  build_runner: ^2.15.0
  freezed: ^3.2.5             # ^4.0.0 only if the project's Dart SDK is >= 3.13
  json_serializable: ^6.14.0
```

Use plain get_it registrations. **Don't add `injectable`**: the codegen isn't worth it for a handful of registrations. If a project already uses it, follow its existing pattern.

Breaking changes to keep in mind:
- **equatable 3**: `EquatableMixin` was removed. Use `with Equatable` (it is now a mixin class) or `extends Equatable`.
- **bloc 9**: `BlocOverrides` was removed. Set `Bloc.observer` directly. `MultiBlocObserver` exists (9.2) for combining observers.
- **freezed 4** requires Dart >= 3.13 (primary constructors) and drops `final` in constructor params. On older SDKs, stay on freezed 3.2.x. The classic `const factory X(...) = _X;` syntax used in this skill works on both.
- **hydrated_bloc 10+**: `HydratedStorage.build(storageDirectory: HydratedStorageDirectory(...))`. In 11, `storage:` is a named constructor param.

## Cubit or Bloc?

| Use **Cubit** when | Use **Bloc** when |
|---|---|
| UI calls simple methods → new state | You need event transformers (debounce, drop, restart) |
| Forms, toggles, settings, simple fetch | Streams/WebSockets, search-as-you-type, pagination |
| Little to no async coordination | You want a traceable event log (`onTransition`) |

Default to Cubit. Move to Bloc when concurrency control or event traceability matters. Every pattern in this skill is shown in both variants where they differ. Never mix the two styles in one class.

## Non-negotiable rules

1. **Layering:** UI → Bloc/Cubit → Repository → Data source (API client, WebSocket, DB). A bloc never touches `http`/`dio`/sockets/`SharedPreferences` directly, and never imports `package:flutter` (no `BuildContext`, no widgets, no `Colors`, no l10n strings). The `avoid_flutter_imports` lint enforces the import rule.
2. **Constructor injection:** dependencies are passed to the constructor as **private** fields (`final TodosRepository _repository;`). Don't call `locator<…>()` inside a bloc, so tests can inject mocks.
3. **Immutable, equatable states.** Every emitted state is a new instance. Never mutate a list held in state. Emitting an equal state is a no-op, which is a frequent cause of "UI doesn't update" bugs.
4. **Blocs expose only `state`/`stream` and `add`.** No public methods or fields on a Bloc (`avoid_public_bloc_methods`). Cubits expose `void`/`Future<void>` methods only (`prefer_void_public_cubit_methods`): results flow through state, not return values.
5. **Catch errors in every handler.** An exception thrown from an `on<E>` handler goes to `onError` and is rethrown. Map exceptions to a failure state, and call `addError(e, st)` so the `BlocObserver` reports it.
6. **The Page owns the bloc.** Pages are `StatefulWidget`s: `_bloc = locator<XBloc>()` in `initState`, `_bloc.close()` in `dispose`. Screen blocs are registered with `registerFactory`. Only a few app-scoped blocs (auth, theme, locale) are `registerLazySingleton` and are never closed by a Page. No `BlocProvider` and no `context.read/watch/select`. Pass `bloc: _bloc` to `BlocBuilder`/`BlocSelector`/`BlocListener`.
7. **Child widgets never see a bloc.** They take plain data and callbacks (`ValueChanged<T>`, `VoidCallback`). The Page maps callbacks to `_bloc.add(...)`.
8. **Streams:** in a Bloc, consume streams with `await emit.forEach(...)` / `emit.onEach(...)` under a `restartable()` handler. In a Cubit, store the `StreamSubscription` and cancel it in `close()`.
9. **Cubit async safety:** after any `await` in a Cubit, check `if (isClosed) return;` before `emit`. (Bloc emitters are cancelled automatically when closed.)
10. **Side effects (navigation, snackbars, dialogs)** happen in the Page's `BlocListener` with `listenWhen`, never inside the bloc.
11. **Bloc-to-bloc:** don't inject one bloc into another. Share a repository stream both can listen to, or forward in the Page with a `BlocListener`.
12. **Rebuild narrowly:** wrap each state-dependent section of the Page in its own `BlocSelector` / `BlocBuilder` with `buildWhen`, not the whole `Scaffold`.
13. **Every bloc ships with a `blocTest`** covering success, failure and edge transitions.

## Canonical feature layout

```
lib/
  app/                  # app.dart, bootstrap.dart, router.dart, di/locator.dart, bloc_observer.dart
  core/                 # network/, realtime/, errors/, shared widgets
  features/<feature>/
    data/               # models (fromJson/toJson), exceptions, data sources, repositories (concrete classes)
    presentation/
      bloc/             # <feature>_bloc.dart + part '<feature>_event.dart' / '<feature>_state.dart'
      view/             # <feature>_page.dart: StatefulWidget that owns the bloc (+ routeName/routePath)
      widgets/          # plain widgets: data + callbacks in, no bloc imports
test/                   # mirrors lib/
```

File naming must match the class: `TodosBloc` → `todos_bloc.dart` (`prefer_file_naming_conventions`). Events and states are `part` files of the bloc file.

## Minimal reference implementation

```dart
// todos_bloc.dart
import 'package:bloc/bloc.dart';
import 'package:bloc_concurrency/bloc_concurrency.dart';
import 'package:equatable/equatable.dart';

part 'todos_event.dart';
part 'todos_state.dart';

class TodosBloc extends Bloc<TodosEvent, TodosState> {
  TodosBloc({required TodosRepository repository})
      : _repository = repository,
        super(const TodosState()) {
    on<TodosFetchRequested>(_onFetchRequested, transformer: droppable());
    on<TodoToggled>(_onToggled, transformer: sequential());
  }

  final TodosRepository _repository;

  Future<void> _onFetchRequested(
    TodosFetchRequested event,
    Emitter<TodosState> emit,
  ) async {
    emit(state.copyWith(status: TodosStatus.loading));
    try {
      final todos = await _repository.fetchTodos();
      emit(state.copyWith(status: TodosStatus.success, todos: todos));
    } on TodosException catch (e, st) {
      addError(e, st);
      emit(state.copyWith(status: TodosStatus.failure, failure: () => e.failure));
    }
  }

  Future<void> _onToggled(TodoToggled event, Emitter<TodosState> emit) async {
    final previous = state.todos;
    // optimistic update
    emit(state.copyWith(todos: [
      for (final t in previous)
        if (t.id == event.id) t.copyWith(done: !t.done) else t,
    ]));
    try {
      await _repository.toggle(event.id);
    } on TodosException catch (e, st) {
      addError(e, st);
      emit(state.copyWith(todos: previous, failure: () => e.failure)); // rollback
    }
  }
}
```

```dart
// todos_event.dart
part of 'todos_bloc.dart';

sealed class TodosEvent extends Equatable {
  const TodosEvent();
  @override
  List<Object?> get props => [];
}

final class TodosFetchRequested extends TodosEvent {
  const TodosFetchRequested();
}

final class TodoToggled extends TodosEvent {
  const TodoToggled(this.id);
  final String id;
  @override
  List<Object?> get props => [id];
}
```

```dart
// todos_state.dart
part of 'todos_bloc.dart';

enum TodosStatus { initial, loading, success, failure }

final class TodosState extends Equatable {
  const TodosState({
    this.status = TodosStatus.initial,
    this.todos = const [],
    this.failure,
  });

  final TodosStatus status;
  final List<Todo> todos;
  final TodosFailure? failure;

  TodosState copyWith({
    TodosStatus? status,
    List<Todo>? todos,
    TodosFailure? Function()? failure, // pass () => null to clear
  }) {
    return TodosState(
      status: status ?? this.status,
      todos: todos ?? this.todos,
      failure: failure != null ? failure() : this.failure,
    );
  }

  @override
  List<Object?> get props => [status, todos, failure];
}
```

When calling `copyWith` with a nullable-clearing field, wrap it: `copyWith(failure: () => e.failure)`.

### Cubit variant (same feature, same `TodosState`)

```dart
// todos_cubit.dart
import 'package:bloc/bloc.dart';
import 'package:equatable/equatable.dart';

part 'todos_state.dart';

class TodosCubit extends Cubit<TodosState> {
  TodosCubit({required TodosRepository repository})
      : _repository = repository,
        super(const TodosState());

  final TodosRepository _repository;

  Future<void> load() async {
    if (state.status == TodosStatus.loading) return; // drop duplicate calls, like droppable()
    emit(state.copyWith(status: TodosStatus.loading));
    try {
      final todos = await _repository.fetchTodos();
      if (isClosed) return;
      emit(state.copyWith(status: TodosStatus.success, todos: todos));
    } on TodosException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      emit(state.copyWith(status: TodosStatus.failure, failure: () => e.failure));
    }
  }

  Future<void> toggle(String id) async {
    emit(state.copyWith(todos: _flip(state.todos, id))); // optimistic update
    try {
      await _repository.toggle(id);
    } on TodosException catch (e, st) {
      addError(e, st);
      if (isClosed) return;
      // Revert only this item. Cubit calls run concurrently, so restoring a
      // snapshot of the whole list would undo other in-flight toggles.
      emit(state.copyWith(todos: _flip(state.todos, id), failure: () => e.failure));
    }
  }

  static List<Todo> _flip(List<Todo> todos, String id) => [
        for (final t in todos)
          if (t.id == id) t.copyWith(done: !t.done) else t,
      ];
}
```

How it differs from the Bloc:
- **Public methods instead of events.** Name them after the intent (`load`, `toggle`, `submit`). They return `void`/`Future<void>` only, and results flow through state.
- **No transformers.** Get `droppable` behavior with a status guard (as in `load`). For `restartable` behavior, use a generation counter (see `ChatCubit` in realtime-websockets.md). When you need debounce/throttle or strict ordering (`sequential`), switch to a Bloc rather than hand-rolling timers and queues.
- **`if (isClosed) return;` after every `await`** before emitting (rule 9).
- **Awaitable from the Page.** `onRefresh: _cubit.load` works directly, with no need to wait on the state stream.

### Equatable or freezed?

Both are production-standard. **Follow the project.** For a new project:
- **Equatable** (above): no codegen. Fine for small and medium features.
- **freezed**: generates `==`, `copyWith` (including setting nullable fields back to `null`), `toString`, union/sealed types and JSON. Prefer it when states have many fields, when you want unions without boilerplate, or when models need `fromJson`/`toJson`. See [bloc-patterns.md → freezed](references/bloc-patterns.md#freezed).

Don't mix both styles within one feature.

## Workflow for a new feature

1. Define the model and the concrete repository in `data/` first. Don't add an abstract repository interface: mocktail mocks concrete classes directly.
2. Choose Cubit vs Bloc (table above) and the state shape. See [bloc-patterns.md](references/bloc-patterns.md): sealed classes for mutually exclusive states, status enum + `copyWith` when data persists across statuses.
3. Write events (Bloc) with past-tense, user/system-intent names: `LoginSubmitted`, `SearchQueryChanged`, `MessagesSubscriptionRequested`.
4. Pick a concurrency transformer per handler (see bloc-patterns.md).
5. Register the repository (lazy singleton) and the bloc (factory) in `locator.dart` ([architecture-and-di.md](references/architecture-and-di.md)).
6. Build the stateful Page that owns the bloc, plus plain child widgets fed with data and callbacks. Add the `GoRoute` using the Page's `routeName`/`routePath` ([ui-integration.md](references/ui-integration.md)).
7. Write `blocTest`s, child-widget tests with plain values, and Page tests with a `MockBloc` registered in the locator ([testing.md](references/testing.md)).
8. If using freezed/json_serializable, run `dart run build_runner build -d`. Then run `dart analyze`, `bloc lint .` (if `bloc_tools` is installed), and `flutter test`.

## References (load as needed)

- [references/architecture-and-di.md](references/architecture-and-di.md): layers, repositories, error mapping, get_it, bootstrap, `BlocObserver`, scoping and auth-session lifetimes.
- [references/bloc-patterns.md](references/bloc-patterns.md): state modeling (Equatable and freezed), events, transformers (debounce/throttle/droppable/restartable), streams, pagination, forms, bloc-to-bloc communication, common pitfalls.
- [references/ui-integration.md](references/ui-integration.md): stateful Page owning the bloc, data + callbacks widgets, builders/listeners/selectors, parameterized pages, dialogs, scoping (screen/flow/app), go_router route constants + auth redirects.
- [references/realtime-websockets.md](references/realtime-websockets.md): a reconnecting WebSocket client, topic subscriptions, repository streams, chat-style bloc, connection status, app lifecycle.
- [references/persistence.md](references/persistence.md): hydrated_bloc setup, serialization, versioning, clearing on logout.
- [references/testing.md](references/testing.md): bloc_test, mocktail, stream-driven tests, transformers/timers, child-widget tests, Page tests with `MockBloc` in the locator, hydrated tests.
