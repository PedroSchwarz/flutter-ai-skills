# UI integration

## The Page owns the bloc; widgets get data + callbacks

- The **Page** is a `StatefulWidget`. It gets its bloc from the locator in `initState`, closes it in `dispose`, and is the **only** widget that touches the bloc. It reads state through `BlocBuilder`/`BlocSelector`/`BlocListener` with an explicit `bloc: _bloc`, and turns user actions into `_bloc.add(...)` calls.
- **Child widgets** (`presentation/widgets/`) are plain widgets. They take the values they render and callbacks (`VoidCallback`, `ValueChanged<T>`, `AsyncCallback`) for what the user does. They never import the bloc, never call the locator, and never use `context.read/watch/select`.

There is no `BlocProvider` and no bloc in the widget tree. The data flow is explicit, widgets are reusable and trivially testable, and there's exactly one place per screen where bloc events originate.

```dart
// features/todos/presentation/view/todos_page.dart
class TodosPage extends StatefulWidget {
  const TodosPage({super.key});

  static const routeName = 'todos';
  static const routePath = '/todos';

  @override
  State<TodosPage> createState() => _TodosPageState();
}

class _TodosPageState extends State<TodosPage> {
  late final TodosBloc _bloc;

  @override
  void initState() {
    super.initState();
    _bloc = locator<TodosBloc>()..add(const TodosFetchRequested());
  }

  @override
  void dispose() {
    _bloc.close();
    super.dispose();
  }

  Future<void> _onRefresh() async {
    _bloc.add(const TodosFetchRequested());
    await _bloc.stream.firstWhere((s) => s.status != TodosStatus.loading);
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<TodosBloc, TodosState>(
      bloc: _bloc,
      listenWhen: (prev, curr) => prev.failure != curr.failure && curr.failure != null,
      listener: (context, state) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(SnackBar(content: Text(state.failure!.message(context))));
      },
      child: Scaffold(
        appBar: AppBar(
          title: BlocSelector<TodosBloc, TodosState, int>(
            bloc: _bloc,
            selector: (state) => state.todos.where((t) => !t.done).length,
            builder: (context, pending) => TodosTitle(pendingCount: pending),
          ),
        ),
        body: BlocBuilder<TodosBloc, TodosState>(
          bloc: _bloc,
          buildWhen: (prev, curr) => prev.status != curr.status || prev.todos != curr.todos,
          builder: (context, state) => switch (state.status) {
            TodosStatus.initial || TodosStatus.loading when state.todos.isEmpty =>
              const Center(child: CircularProgressIndicator()),
            TodosStatus.failure when state.todos.isEmpty =>
              ErrorView(onRetry: () => _bloc.add(const TodosFetchRequested())),
            _ => TodosList(
                todos: state.todos,
                onToggled: (id) => _bloc.add(TodoToggled(id)),
                onRefresh: _onRefresh,
              ),
          },
        ),
      ),
    );
  }
}
```

```dart
// features/todos/presentation/widgets/todos_list.dart
class TodosList extends StatelessWidget {
  const TodosList({
    required this.todos,
    required this.onToggled,
    required this.onRefresh,
    super.key,
  });

  final List<Todo> todos;
  final ValueChanged<String> onToggled;
  final AsyncCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: ListView.builder(
        itemCount: todos.length,
        itemBuilder: (context, i) => TodoTile(
          todo: todos[i],
          onToggled: () => onToggled(todos[i].id),
        ),
      ),
    );
  }
}
```

`failure.message(context)` is a UI-layer extension on the failure enum that returns localized text. The bloc never sees strings.

### Cubit variant of the Page

Same structure. Only the field type and the callbacks change: callbacks call cubit methods, often as tear-offs.

```dart
class _TodosPageState extends State<TodosPage> {
  late final TodosCubit _cubit;

  @override
  void initState() {
    super.initState();
    _cubit = locator<TodosCubit>()..load();
  }

  @override
  void dispose() {
    _cubit.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<TodosCubit, TodosState>(
      bloc: _cubit,
      listenWhen: (prev, curr) => prev.failure != curr.failure && curr.failure != null,
      listener: (context, state) => ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(state.failure!.message(context)))),
      child: Scaffold(
        appBar: AppBar(
          title: BlocSelector<TodosCubit, TodosState, int>(
            bloc: _cubit,
            selector: (state) => state.todos.where((t) => !t.done).length,
            builder: (context, pending) => TodosTitle(pendingCount: pending),
          ),
        ),
        body: BlocBuilder<TodosCubit, TodosState>(
          bloc: _cubit,
          buildWhen: (prev, curr) => prev.status != curr.status || prev.todos != curr.todos,
          builder: (context, state) => switch (state.status) {
            TodosStatus.initial || TodosStatus.loading when state.todos.isEmpty =>
              const Center(child: CircularProgressIndicator()),
            TodosStatus.failure when state.todos.isEmpty => ErrorView(onRetry: _cubit.load),
            _ => TodosList(
                todos: state.todos,
                onToggled: _cubit.toggle,
                onRefresh: _cubit.load, // the Future completes when loading is done
              ),
          },
        ),
      ),
    );
  }
}
```

The child widgets (`TodosList`, `ErrorView`, `TodosTitle`) are identical in both variants. They only know data and callbacks, so swapping a Bloc for a Cubit never touches them.

### Rules

- **Close only what you created.** The Page closes its bloc in `dispose`, so that bloc **must** be registered as a factory (`registerFactory` / `registerFactoryParam`). Never `close()` an app-scoped singleton bloc (see Scoping).
- **Rebuild narrowly from the Page.** `build()` of the Page runs rarely. Wrap each section that depends on state in its own `BlocSelector`/`BlocBuilder` (with `buildWhen`), as with the title and body above. Don't wrap the whole `Scaffold` in a single `BlocBuilder`.
- **Pass the minimum data down.** Pass `List<Todo>` or `int pendingCount`, not the whole `TodosState`, so widgets stay decoupled from the bloc's state shape and can be `const`.
- **Map callbacks to events in the Page:** `onToggled: (id) => _bloc.add(TodoToggled(id))`. Widgets name callbacks after the user action (`onToggled`, `onSubmitted`), not after events.
- **Callback drilling is a smell, not a reason to pass the bloc.** If a callback goes through more than ~2 widget levels, flatten the tree (compose sections in the Page) or split the screen into sub-pages, each owning its own bloc.
- Side effects (snackbars, dialogs, navigation) go in the Page's `BlocListener` with `listenWhen`.

### Which widget to use (always with `bloc: _bloc`)

| Need | Use |
|---|---|
| Dispatch an event / call a cubit method | `_bloc.add(...)` / `_cubit.method()` in the Page's callbacks |
| Rebuild a section on state changes | `BlocBuilder` + `buildWhen` |
| Rebuild only when one derived value changes | `BlocSelector` |
| One-off side effects (navigate, snackbar, dialog, analytics) | `BlocListener` + `listenWhen` |
| Both for the same section | `BlocConsumer` (`buildWhen` + `listenWhen`) |
| Several listeners | `MultiBlocListener` (each listener with its own `bloc:`) |

## Pages that need parameters

Pass the parameter to the Page, then to the locator factory:

```dart
class ChatPage extends StatefulWidget {
  const ChatPage({required this.roomId, super.key});

  static const routeName = 'chat';
  static const routePath = '/chat/:roomId';

  final String roomId;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final ChatBloc _bloc;

  @override
  void initState() {
    super.initState();
    _bloc = locator<ChatBloc>(param1: widget.roomId)..add(const ChatStarted());
  }

  @override
  void dispose() {
    _bloc.close();
    super.dispose();
  }
  ...
}

// router
GoRoute(
  name: ChatPage.routeName,
  path: ChatPage.routePath,
  builder: (_, state) {
    final roomId = state.pathParameters['roomId']!;
    return ChatPage(key: ValueKey(roomId), roomId: roomId);
  },
),

// navigating
context.goNamed(ChatPage.routeName, pathParameters: {'roomId': room.id});
```

The `ValueKey(roomId)` matters: if go_router reuses the route for a different room, the key forces a new `State`, so the old bloc is closed and a new one is created for the new room. Without it, `initState` doesn't run again and the page keeps showing the old room.

## Dialogs and bottom sheets

They get data and callbacks like any other widget. The Page wires them to its bloc:

```dart
Future<void> _openEditor(Todo todo) async {
  final title = await showModalBottomSheet<String>(
    context: context,
    builder: (_) => TodoEditorSheet(initialTitle: todo.title),
  );
  if (title != null) _bloc.add(TodoRenamed(todo.id, title));
}
```

If the sheet must show **live** bloc state while open, build it with a `BlocBuilder(bloc: _bloc, ...)` inside the Page's `builder:` closure, and still pass data + callbacks to the sheet widget.

## Scoping

| Scope | Lifetime | Registration | Owner / closed by |
|---|---|---|---|
| Screen | while the page is open | `registerFactory` / `registerFactoryParam` | the Page's `State` (`dispose`) |
| Flow (several screens share it) | while the flow is open | `registerFactory` | a flow wrapper page or a `ShellRoute` builder widget that is itself a `StatefulWidget`, passing data/callbacks to the child pages |
| App (`AuthBloc`, `ThemeCubit`, `LocaleCubit`, `ConnectivityCubit`) | whole app | `registerLazySingleton(..., dispose: (b) => b.close())` | the locator (`locator.reset()`), **never** a Page |

App-scoped blocs are read straight from the locator wherever they're needed (`locator<AuthBloc>()`), always from Page or app-level code, never from child widgets. Keep this list short. Anything holding user data must be reset on logout.

```dart
// app/app.dart
class App extends StatefulWidget {
  const App({super.key});
  @override
  State<App> createState() => _AppState();
}

class _AppState extends State<App> {
  final _authBloc = locator<AuthBloc>();
  final _themeCubit = locator<ThemeCubit>();
  late final GoRouter _router = createRouter(_authBloc);

  @override
  void dispose() {
    _router.dispose();
    super.dispose(); // app-scoped blocs are not closed here; the locator owns them
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<AuthBloc, AuthState>(
      bloc: _authBloc,
      listener: (context, state) => switch (state) {
        Authenticated() => locator<RealtimeClient>().connect(),
        _ => locator<RealtimeClient>().disconnect(),
      },
      child: BlocSelector<ThemeCubit, ThemeState, ThemeMode>(
        bloc: _themeCubit,
        selector: (state) => state.mode,
        builder: (context, mode) => MaterialApp.router(
          routerConfig: _router,
          themeMode: mode,
        ),
      ),
    );
  }
}
```

## go_router integration

### Route constants

Each Page declares `static const routeName` (for `goNamed`/`pushNamed`) and `routePath`. The router references them, so names and paths are never duplicated as string literals:

```dart
GoRoute(
  name: TodosPage.routeName,
  path: TodosPage.routePath,
  builder: (_, _) => const TodosPage(),
),

context.goNamed(TodosPage.routeName);
```

### Auth redirect driven by a bloc

```dart
/// Adapts any bloc/cubit stream to a Listenable for GoRouter.refreshListenable.
class StreamListenable extends ChangeNotifier {
  StreamListenable(Stream<dynamic> stream) {
    _subscription = stream.listen((_) => notifyListeners());
  }
  late final StreamSubscription<dynamic> _subscription;

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}

GoRouter createRouter(AuthBloc authBloc) => GoRouter(
  refreshListenable: StreamListenable(authBloc.stream),
  redirect: (context, state) {
    final location = state.matchedLocation;
    return switch (authBloc.state) {
      AuthUnknown() => location == SplashPage.routePath ? null : SplashPage.routePath,
      Unauthenticated() => location == LoginPage.routePath ? null : LoginPage.routePath,
      Authenticated() =>
        location == LoginPage.routePath || location == SplashPage.routePath ? HomePage.routePath : null,
    };
  },
  routes: [...],
);
```

Create the router **once** (as `late final` in the app's `State`, as above). Recreating it in `build` resets navigation.

### Navigation as a reaction to state

```dart
BlocListener<CheckoutBloc, CheckoutState>(
  bloc: _bloc,
  listenWhen: (p, c) => p.status != c.status && c.status == CheckoutStatus.success,
  listener: (context, state) => context.goNamed(
    OrderPage.routeName,
    pathParameters: {'orderId': state.orderId!},
  ),
  child: ...,
)
```

## Loading/overlay patterns

- Don't put `isLoading` booleans in many places. Derive them from `status`.
- For a blocking overlay during submit, have a `BlocSelector(bloc: _bloc, selector: (s) => s.status == FormStatus.submitting, ...)` in the Page pass `isSubmitting` to the form widget, which wraps itself in an `AbsorbPointer` + progress indicator.
- For pull-to-refresh, the Page passes an `AsyncCallback` that awaits the next non-loading state (`_onRefresh` above).
