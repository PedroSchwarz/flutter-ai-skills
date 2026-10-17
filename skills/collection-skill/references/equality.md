# Collection equality

Dart's `==` on `List`, `Map` and `Set` is **identity**: `[1, 2] == [1, 2]` is `false`. Every `Equality<E>` in package:collection has `equals(a, b)`, `hash(x)` and `isValidKey(o)`.

| Class | Compares | Order matters |
|---|---|---|
| `ListEquality<E>([inner])` | element by element | yes |
| `IterableEquality<E>([inner])` | element by element, any iterable | yes |
| `SetEquality<E>([inner])` | same elements | no |
| `UnorderedIterableEquality<E>([inner])` | same elements **with counts** (`[1, 2, 2]` vs `[2, 1, 2]` → equal) | no |
| `MapEquality<K, V>(keys:, values:)` | same keys, equal values | no |
| `DeepCollectionEquality([base])` | nested lists/maps/sets recursively | lists: yes |
| `DeepCollectionEquality.unordered([base])` | nested, ignoring list order | no |
| `DefaultEquality` / `IdentityEquality` | `==` / `identical` | — |
| `EqualityBy<E, F>(key, [inner])` | by a derived key (e.g. `id`) | — |
| `CaseInsensitiveEquality` | ASCII-case-insensitive strings | — |
| `MultiEquality([...])` | the first equality that `isValidKey` the value | — |

For a quick one-off comparison, use the list extension `a.equals(b)`.

The `inner` argument composes: `ListEquality(SetEquality())` compares lists of sets.

## Value classes with collection fields

**Prefer Equatable or freezed.** Both compare `List`/`Map`/`Set` fields deeply and hash them consistently, so nothing extra is needed:

```dart
final class Todo extends Equatable {
  const Todo(this.id, this.title, {this.tags = const []});
  final String id;
  final String title;
  final List<String> tags;
  @override
  List<Object?> get props => [id, title, tags]; // tags compared element by element
}
```

freezed generates `DeepCollectionEquality().equals/hash` for collection fields. It also wraps collection fields in unmodifiable views by default, so `todo.tags.add(...)` throws. That's intended.

**A hand-written `==` must deep-compare in both `==` and `hashCode`:**

```dart
class Point {
  const Point(this.x, this.tags);
  final int x;
  final List<String> tags;

  static const _tagsEq = ListEquality<String>();

  @override
  bool operator ==(Object other) => other is Point && other.x == x && _tagsEq.equals(other.tags, tags);

  @override
  int get hashCode => Object.hash(x, _tagsEq.hash(tags)); // not tags.hashCode
}
```

If `hashCode` uses `tags.hashCode` while `==` uses `ListEquality`, equal objects get different hashes. Sets and maps then keep duplicates or fail lookups.

Why this matters for state:
- Bloc drops an `emit` whose state `==` the current one.
- Riverpod notifiers and rxdart-backed repositories that skip equal values rely on `==` too.

Identity equality on a list field makes every rebuild look like a change. Mutating a list in place and re-emitting it makes a real change look like no change.

## "Same entity" vs "same value"

Value equality (all fields) is right for states. For "is this the same item" (dedupe by id, selection sets), use a key-based equality instead of overriding `==` to compare only `id`:

```dart
final byId = EqualityBy<Todo, String>((t) => t.id);   // not const: takes a closure
byId.equals(const Todo('1', 'x'), const Todo('1', 'y')); // true

final unique = EqualitySet<Todo>(byId)..addAll(todos);   // first one per id wins
final cache = EqualityMap<Todo, int>(byId);
```

Overriding `==` to compare only `id` breaks bloc: an edited todo with the same id would equal the old one, so the edit never emits.

For string keys where case doesn't matter (emails, headers, tags), use `CaseInsensitiveEquality()` or a `CanonicalizedMap` (see structures-and-algorithms.md).

## Tests

`expect(actual, matcher)` already compares lists and maps deeply (`equals`), so tests don't need these classes. Use them in production code and in `==`/`hashCode`.
