# Patterns

## Realtime pushes into the same subject

When the server pushes changes (a WebSocket client exposing `topic(name)` as a `Stream<Map<String, dynamic>>`), the repository subscribes once and routes pushes through the same `_set`. Consumers then can't tell a push from a local edit, which is the point.

```dart
class UserRepository {
  UserRepository({required RealtimeClient realtime, required UserCache cache}) : _cache = cache {
    _pushSubscription = realtime.topic('user.updated').map(User.fromJson).listen(_set);
  }

  final UserCache _cache;
  final _user = BehaviorSubject<User?>.seeded(null);
  late final StreamSubscription<User> _pushSubscription;

  ValueStream<User?> get user => _user.stream;

  Future<void> dispose() async {
    await _pushSubscription.cancel();
    await _user.close();
  }
  // ...
}
```

- Cancel inner subscriptions in `dispose()` **before** closing the subject.
- A push can land while an optimistic update is in flight. The `identical` check in the rollback keeps the push.
- If pushes must only flow while signed in, subscribe on login and cancel in `clear()` instead of in the constructor.

## Cache-then-network

```dart
/// Called once at startup (e.g. from the splash flow), before the first refresh.
Future<void> restore() async {
  final cached = await _cache.read();
  if (cached != null && _user.value == null) _set(cached); // don't overwrite fresher data
}

void _set(User? next) {
  if (_user.isClosed || _user.value == next) return;
  _user.add(next);
  unawaited(_cache.write(next)); // write-through; clear() also wipes the cache
}
```

The stream emits the cached user, then the network one when `refresh()` lands. The bloc needs no special code. For a `User` that is purely a cache of server data, prefer this over a `HydratedCubit`: the cache belongs with the data, not with one screen's state.

## Unseeded subjects

Use one when "unknown" must differ from every real value, e.g. a `Settings` object that has no sensible default before it loads:

```dart
final _settings = BehaviorSubject<Settings>();          // empty until load()
ValueStream<Settings> get settings => _settings.stream;
Settings? get currentSettings => _settings.valueOrNull; // never .value
```

Listeners get nothing until the first `add`, and `combineLatest` with this source waits too. Often a sealed type is clearer than an empty subject: `BehaviorSubject<SessionState>.seeded(const SessionUnknown())` with `SessionUnknown` / `SignedOut` / `SignedIn(user)`. It's explicit, and `.value` is always safe.

## Collections and entities by id

For a list that several screens edit (cart, favorites), keep **one** subject of an immutable collection:

```dart
final _items = BehaviorSubject<List<CartItem>>.seeded(const []);
ValueStream<List<CartItem>> get items => _items.stream;

void _set(List<CartItem> next) {
  if (_items.isClosed || listEquals(_items.value, next)) return; // or a freezed wrapper class
  _items.add(List.unmodifiable(next));
}
```

A consumer interested in one entity derives it: `items.map((all) => all.firstWhereOrNull((i) => i.id == id)).distinct()` (`firstWhereOrNull` is from `package:collection`). Don't create a subject per id unless the set is huge, and if you do, keep them in a `Map<String, BehaviorSubject<T>>` that you close on `clear()`/`dispose()`.

`listEquals` comes from Flutter's foundation. In pure Dart use `const ListEquality().equals` from `package:collection`, or wrap the list in a freezed class (its `==` compares list fields deeply).

## Session scopes

With a get_it `session` scope (`pushNewScope` on login, `popScopesTill` on logout), register user-specific repositories inside the scope with `dispose: (r) => r.dispose()`. Popping the scope closes their subjects. Every Page using them must already be gone (the logout redirect does that), and in-flight requests are safe because `_set` checks `isClosed`.

With app-lifetime singletons instead, `clear()` must reset **every** subject the repository owns and cancel session-only subscriptions.

## When to outgrow a subject

If the data is large, relational, or must survive restarts with queries (filter/sort on device), use a local database that already exposes reactive queries (drift's `watch()`, Isar/ObjectBox watchers). The repository then returns those streams directly (pass-through, per the table in SKILL.md) and the subject goes away.
