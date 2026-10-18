# Testing

## The repository

Mock the data source (`ApiClient`), use the real repository, and assert on the stream with `emitsInOrder`. A seeded subject emits its current value first.

```dart
class _MockApiClient extends Mock implements ApiClient {}

const _json = {'id': '1', 'name': 'Ada', 'email': 'ada@x.dev'};
const _ada = User(id: '1', name: 'Ada', email: 'ada@x.dev');

void main() {
  late _MockApiClient client;
  late UserRepository repository;

  setUp(() {
    client = _MockApiClient();
    repository = UserRepository(client: client);
  });
  tearDown(() => repository.dispose());

  test('refresh publishes the user', () async {
    when(() => client.get('/me')).thenAnswer((_) async => _json);
    final expectation = expectLater(repository.user, emitsInOrder([null, _ada]));
    await repository.refresh();
    await expectation;
    expect(repository.currentUser, _ada);
  });

  test('an equal user is not re-emitted', () async {
    when(() => client.get('/me')).thenAnswer((_) async => _json);
    final got = <User?>[];
    final sub = repository.user.listen(got.add);
    await repository.refresh();
    await repository.refresh();
    await Future<void>.delayed(Duration.zero); // let the replay/adds deliver
    expect(got, [null, _ada]);
    await sub.cancel();
  });

  test('failed updateName rolls back and rethrows', () async {
    when(() => client.get('/me')).thenAnswer((_) async => _json);
    when(() => client.patch('/me', body: any(named: 'body'))).thenThrow(const ApiException(ApiErrorType.network));
    await repository.refresh();
    await expectLater(
      repository.updateName('Grace'),
      throwsA(isA<UserException>().having((e) => e.failure, 'failure', UserFailure.network)),
    );
    expect(repository.currentUser, _ada);
  });

  test('rollback does not clobber a newer value', () async {
    when(() => client.get('/me')).thenAnswer((_) async => _json);
    final patch = Completer<Object?>();
    when(() => client.patch('/me', body: any(named: 'body'))).thenAnswer((_) => patch.future);
    await repository.refresh();
    final update = repository.updateName('Grace');
    repository.clear(); // logout while the request is in flight
    patch.completeError(const ApiException(ApiErrorType.server, statusCode: 500));
    await expectLater(update, throwsA(isA<UserException>()));
    expect(repository.currentUser, isNull);
  });

  test('a request finishing after dispose does not throw', () async {
    final response = Completer<Object?>();
    when(() => client.get('/me')).thenAnswer((_) => response.future);
    final pending = repository.refresh();
    await repository.dispose();
    response.complete(_json);
    await expectLater(pending, completion(_ada));
  });
}
```

Start `expectLater` **before** the action, so the expectation subscribes first and sees the whole sequence.

## Blocs and cubits that consume it

Mock the repository, but back its stream getter with a **real** `BehaviorSubject` that the test controls. That keeps replay semantics identical to production, and the snapshot getter reads the same subject.

```dart
class _MockUserRepository extends Mock implements UserRepository {}

late _MockUserRepository repository;
late BehaviorSubject<User?> user;

setUp(() {
  repository = _MockUserRepository();
  user = BehaviorSubject<User?>.seeded(null);
  when(() => repository.user).thenAnswer((_) => user.stream);
  when(() => repository.currentUser).thenAnswer((_) => user.value);
});
tearDown(() => user.close());

test('initial state uses the current user synchronously', () {
  user.add(_ada);
  expect(ProfileCubit(repository: repository).state, const ProfileState(user: _ada));
});

blocTest<ProfileCubit, ProfileState>(
  'follows repository changes',
  build: () => ProfileCubit(repository: repository),
  act: (_) => user
    ..add(_ada)
    ..add(null),
  expect: () => const [ProfileState(user: _ada), ProfileState()],
);

blocTest<ProfileCubit, ProfileState>(
  'load: loading, then the user from the stream, then idle',
  setUp: () => when(() => repository.refresh()).thenAnswer((_) async {
    user.add(_ada); // what the real repository does
    return _ada;
  }),
  build: () => ProfileCubit(repository: repository),
  act: (c) => c.load(),
  expect: () => const [
    ProfileState(status: ProfileStatus.loading()),
    ProfileState(user: _ada, status: ProfileStatus.loading()),
    ProfileState(user: _ada),
  ],
);

test('close cancels the subscription', () async {
  final cubit = ProfileCubit(repository: repository);
  await cubit.close();
  expect(user.hasListener, isFalse);
});
```

For a Bloc that subscribes on an event, let the subscription attach before pushing values:

```dart
blocTest<ProfileBloc, ProfileState>(
  'mirrors the repository',
  build: () => ProfileBloc(repository: repository),
  act: (b) async {
    b.add(const ProfileSubscriptionRequested());
    await Future<void>.delayed(Duration.zero);
    user.add(_ada);
  },
  expect: () => const [ProfileState(user: _ada)],
);
```

Notes:
- **The duplicate guard is tested.** Without the `user != state.user` check, the "follows repository changes" and "mirrors the repository" expectations fail with an extra leading `ProfileState()` from the replay.
- Don't stub `user` with `Stream.value(...)` or a `StreamController`. Those don't replay, so tests pass while production behaves differently, or the other way round.
- `user.hasListener` is a cheap leak check for any consumer.
