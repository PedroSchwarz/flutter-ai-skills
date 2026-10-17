# Testing the HTTP layer

Test through a real `Dio` with a fake `HttpClientAdapter`. Interceptors, error mapping and the refresh flow all run for real, and only the network is replaced. Don't mock `Dio` itself: interceptor chains can't be meaningfully mocked.

```dart
typedef Handler = FutureOr<ResponseBody> Function(RequestOptions options);

class FakeAdapter implements HttpClientAdapter {
  FakeAdapter(this.handler);
  Handler handler;
  final requests = <RequestOptions>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options, Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options);
    await requestStream?.drain<void>(); // consume the body like a real adapter
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody json(Object? body, [int status = 200, Map<String, List<String>> headers = const {}]) =>
    ResponseBody.fromString(jsonEncode(body), status, headers: {
      Headers.contentTypeHeader: [Headers.jsonContentType],
      ...headers,
    });
```

The adapter drains the request body like a real one would. Without that, single-use bodies (`FormData`) don't fail in tests the way they fail in production.

An in-memory `SecureStorage` keeps `TokenStorage` real:

```dart
class MemorySecureStorage extends Fake implements SecureStorage {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}
```

## Setup

```dart
final config = AppConfig(flavor: Flavor.development, apiUrl: Uri.parse('https://api.test'), wsUri: Uri.parse('wss://api.test/ws'));
const t1 = AuthTokens(accessToken: 'a1', refreshToken: 'r1');
const t2 = AuthTokens(accessToken: 'a2', refreshToken: 'r2');

  late FakeAdapter adapter;
  late TokenStorage tokens;
  late int expiredCalls;
  late ApiClient client;

  setUp(() async {
    adapter = FakeAdapter((_) => json({}));
    tokens = TokenStorage(MemorySecureStorage());
    expiredCalls = 0;
    client = ApiClient(createDio(
      config: config,
      tokens: tokens,
      onSessionExpired: () => expiredCalls++,
      adapter: adapter,
    ));
  });
```

`createDio(adapter:)` installs the fake on both the main and the refresh `Dio`.

## Error mapping

```dart
    test('maps status codes and server message', () async {
      adapter.handler = (_) => json({'message': 'nope'}, 404);
      await expectLater(
        client.get('/x'),
        throwsA(isA<ApiException>()
            .having((e) => e.type, 'type', ApiErrorType.notFound)
            .having((e) => e.statusCode, 'status', 404)
            .having((e) => e.message, 'message', 'nope')),
      );
    });
```

Connection errors: `adapter.handler = (o) => throw DioException.connectionError(requestOptions: o, reason: 'offline');` gives `ApiErrorType.network`.

## Refresh flow

These are the tests that matter most. Each one guards a real production incident.

```dart
    test('401 -> refresh -> retry with the new token', () async {
      await tokens.write(t1);
      adapter.handler = (o) {
        if (o.path == '/auth/refresh') return json(t2.toJson());
        return o.headers['Authorization'] == 'Bearer a2' ? json({'ok': true}) : json({}, 401);
      };
      expect(await client.get('/me'), {'ok': true});
      expect(await tokens.read(), t2);
      expect(adapter.requests.map((r) => r.path), ['/me', '/auth/refresh', '/me']);
      expect(adapter.requests[1].headers.containsKey('Authorization'), isFalse);
    });

    test('concurrent 401s refresh once', () async {
      await tokens.write(t1);
      adapter.handler = (o) async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (o.path == '/auth/refresh') return json(t2.toJson());
        return o.headers['Authorization'] == 'Bearer a2' ? json({'ok': o.path}) : json({}, 401);
      };
      final results = await Future.wait([client.get('/a'), client.get('/b'), client.get('/c')]);
      expect(results, [{'ok': '/a'}, {'ok': '/b'}, {'ok': '/c'}]);
      expect(adapter.requests.where((r) => r.path == '/auth/refresh'), hasLength(1));
    });

    test('refresh failing offline keeps the session', () async {
      await tokens.write(t1);
      adapter.handler = (o) {
        if (o.path == '/auth/refresh') throw DioException.connectionError(requestOptions: o, reason: 'offline');
        return json({}, 401);
      };
      await expectLater(client.get('/me'), throwsA(isA<ApiException>()));
      expect(await tokens.read(), t1);
      expect(expiredCalls, 0);
    });
```

Also cover:
- A **rejected refresh** (401 from `/auth/refresh`): tokens are cleared and `onSessionExpired` is called once.
- A **retry that fails again** doesn't hang. Wrap it in `.timeout(const Duration(seconds: 2))`, which is what catches the deadlock if someone routes the retry through the main `Dio` (verified: those tests hang and fail then).
- A **multipart upload** survives the post-refresh retry (the `FormData.clone()`).
- **Signed out**: a 401 passes straight through with no refresh call.

## Retry policy

Build a bare `Dio` with only `RetryInterceptor(dio: dio, baseDelay: Duration.zero)` so tests don't sleep:

```dart
  group('RetryInterceptor', () {
    late Dio dio;
    late FakeAdapter a;
    setUp(() {
      dio = Dio(BaseOptions(baseUrl: 'https://api.test'));
      a = FakeAdapter((_) => json({}));
      dio.httpClientAdapter = a;
      dio.interceptors.add(RetryInterceptor(dio: dio, baseDelay: Duration.zero));
    });

    test('GET 503 twice, then 200', () async {
      var n = 0;
      a.handler = (_) => ++n < 3 ? json({}, 503) : json({'ok': true});
      final r = await dio.get<Object?>('/x');
      expect(r.data, {'ok': true});
      expect(a.requests, hasLength(3));
    });
  });
```

Also: POST isn't retried unless forced, 4xx isn't retried, and `maxAttempts` is respected.

## Repositories and blocs

Repositories: mock `ApiClient` (`class _MockApiClient extends Mock implements ApiClient {}`) and throw `ApiException(ApiErrorType.network)` etc. to test the mapping to feature failures. Blocs: mock the repository as in bloc-skill. Neither should know dio exists, except a bloc test that checks `CancelToken.isCancelled`.
