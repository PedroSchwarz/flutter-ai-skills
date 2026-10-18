---
name: dio-networking-skill
description: Production HTTP layer for Flutter with dio 5.11. Use when creating or reviewing an ApiClient, Dio setup, BaseOptions/timeouts, interceptors (auth bearer token, token refresh on 401 with queued concurrent requests, retry with backoff, logging), mapping DioException to typed errors, cancellation (CancelToken) from blocs, multipart uploads/downloads with progress, or testing HTTP code with a fake HttpClientAdapter. Trigger on dio, Dio, DioException, Interceptor, QueuedInterceptor, CancelToken, FormData, refresh token, 401 handling, retry, or "API client" in a Flutter/Dart project.
---

# HTTP with dio

Before writing code, read `pubspec.yaml` and any existing client. **Match the project's conventions.** The HTTP layer here doesn't depend on any state management package. Only the cancellation examples show a bloc, with a Riverpod variant next to them.

```yaml
dependencies:
  dio: ^5.11.1   # verified Oct 2026; Dart >= 2.18
```

Since 5.11, `DioExceptionType` has `transformTimeout`, so an exhaustive `switch` over the enum must handle it. Since 5.10, a cancelled request no longer stalls a `QueuedInterceptor`. Don't support older 5.x.

## Fit the project first

| The project has | Do this |
|---|---|
| An existing API client or error type | Extend it with the rules below. Don't add a second client |
| A token store (secure storage wrapper) | Pass it to `AuthInterceptor`. It only needs `read()`, `write()` and `clear()` (see **What the interceptor needs**) |
| No auth | Leave `AuthInterceptor` out of `createDio` |
| `get_it` | **Wiring** below |
| Other DI | Call `createDio(...)` once at startup, wrap it in `ApiClient`, and provide that single instance |
| A config object for base URL and logging | Pass its values to `createDio`. Otherwise pass `baseUrl`/`logHttp` directly |
| Repositories with feature failures (`TodosFailure`, ...) | Map `ApiException` to them as in **Repository mapping** |

## Layering

```
data/network/
  api_client.dart         ApiClient: get/post/put/patch/delete -> decoded JSON, throws ApiException only
  api_exception.dart      ApiException + ApiErrorType (transport-level, not feature-level)
  auth_interceptor.dart   bearer token + single-flight refresh on 401
  retry_interceptor.dart  transient failures, idempotent requests only
  dio_factory.dart        createDio(): options, interceptor order, logging
```

- **dio stays in `data/`.** Repositories depend on `ApiClient` and catch `ApiException`. The presentation layer (blocs, notifiers, widgets) never sees `Dio`, `Response`, `FormData` or `DioException`. The one exception is `CancelToken`, which presentation code creates and passes down.
- **Two error levels.** `ApiException(ApiErrorType)` describes the transport. Each repository maps it to its own feature failure (an enum such as `TodosFailure` inside a typed exception), which the UI turns into localized text.
- **Repositories parse JSON into models** (`Todo.fromJson`). `ApiClient` returns `Object?` and stays generic.

## Rules

1. **One `Dio` per backend**, created by `createDio`, registered as a lazy singleton wrapped in `ApiClient`, and closed by the locator. Never `Dio()` inline in a repository.
2. **Always set timeouts.** dio's defaults are infinite. Use `connectTimeout` around 10s and `receiveTimeout` around 20s. Skip `sendTimeout` globally (it warns on web for bodies), and set a long one per upload instead.
3. **`baseUrl` comes from `AppConfig`** (flavors skill). Request paths are relative (`/todos`).
4. **Interceptor order is `[Auth, Retry, Log]`.**
   - Auth runs first so every attempt carries the current token.
   - Retry re-sends through the same `Dio`, so retried attempts get a fresh token too.
   - Logging runs last and sees the final request. Enable it only in development (`config.logHttp`), and never log headers, since they contain `Authorization`.
5. **Token refresh is single-flight.** `AuthInterceptor extends QueuedInterceptor`, so 401s are handled one at a time. The first one refreshes. Each later one compares the token **it was sent with** to the stored token and simply retries if they differ.
6. **Refresh and post-refresh retry go through a second `Dio` without the auth interceptor.** Calling the main `Dio` from inside a `QueuedInterceptor` deadlocks as soon as that inner call fails: its error waits in the queue behind the handler that's waiting for it. This was verified by a test that hangs when you swap in the main Dio.
7. **Only a rejected refresh ends the session.** A 400, 401 or 403 from `/auth/refresh` clears tokens and calls `onSessionExpired`, which leads to `AuthRepository`, then `AuthBloc`, then the router redirect. A network error during refresh keeps the tokens, so airplane mode doesn't log anyone out.
8. **Retry only what's safe.** GET, HEAD, OPTIONS, PUT and DELETE are retried on a connection error, connect/receive timeout, 408, 429, 502, 503 or 504. Use exponential backoff with full jitter, honor `Retry-After`, and allow 3 attempts in total. POST is retried only with `extra: {RetryInterceptor.force: true}`, when the request carries an idempotency key.
9. **`FormData` is single-use.** Any interceptor that re-sends a request must `clone()` it, or the retry fails with `unknown`. Both interceptors below do. This was verified by a test that fails without the clone.
10. **Cancellation:** pass a `CancelToken` for work that can be superseded (search, a screen being closed). `ApiErrorType.cancelled` must be ignored by blocs, never shown as an error (see references/advanced.md).
11. **JSON decoding is already off the UI thread for large bodies.** dio's default `FusedTransformer` decodes responses over 50 KB in a background isolate. Don't add `compute()` around `jsonDecode` on dio responses. Do it for the model mapping only if profiling shows it's heavy.
12. **Never log or `toString()` tokens.** `AuthTokens.toString()` is redacted, and `LogInterceptor` has `requestHeader: false`.

## ApiException

```dart
// data/network/api_exception.dart
enum ApiErrorType { network, timeout, cancelled, unauthorized, forbidden, notFound, conflict, validation, server, unknown }

class ApiException implements Exception {
  const ApiException(this.type, {this.statusCode, this.message, this.data, this.cause});

  factory ApiException.fromDio(DioException e) {
    final status = e.response?.statusCode;
    final data = e.response?.data;
    return ApiException(
      switch (e.type) {
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.transformTimeout =>
          ApiErrorType.timeout,
        DioExceptionType.connectionError => ApiErrorType.network,
        DioExceptionType.cancel => ApiErrorType.cancelled,
        DioExceptionType.badResponse => switch (status) {
            401 => ApiErrorType.unauthorized,
            403 => ApiErrorType.forbidden,
            404 => ApiErrorType.notFound,
            409 => ApiErrorType.conflict,
            400 || 422 => ApiErrorType.validation,
            final s? when s >= 500 => ApiErrorType.server,
            _ => ApiErrorType.unknown,
          },
        DioExceptionType.unknown when e.error is SocketException => ApiErrorType.network,
        DioExceptionType.badCertificate || DioExceptionType.unknown => ApiErrorType.unknown,
      },
      statusCode: status,
      message: data is Map ? data['message'] as String? : null,
      data: data,
      cause: e,
    );
  }

  final ApiErrorType type;
  final int? statusCode;

  /// Server-provided message, for logs. Show localized text mapped from [type] instead.
  final String? message;

  /// Raw error body, e.g. field errors for [ApiErrorType.validation].
  final Object? data;
  final Object? cause;

  bool get isConnectivity => type == ApiErrorType.network || type == ApiErrorType.timeout;

  @override
  String toString() => 'ApiException($type, $statusCode, $message)';
}
```

## ApiClient

```dart
// data/network/api_client.dart
/// Thin wrapper over Dio: returns decoded JSON and throws only [ApiException].
class ApiClient {
  ApiClient(this._dio);

  final Dio _dio;

  Future<Object?> get(String path, {Map<String, dynamic>? query, CancelToken? cancelToken}) =>
      _send(() => _dio.get<Object?>(path, queryParameters: query, cancelToken: cancelToken));

  /// [authenticated] false for login/register: no token is sent and a 401 never triggers a refresh.
  Future<Object?> post(
    String path, {
    Object? body,
    Map<String, dynamic>? query,
    bool authenticated = true,
    CancelToken? cancelToken,
  }) =>
      _send(() => _dio.post<Object?>(
            path,
            data: body,
            queryParameters: query,
            options: Options(extra: {AuthInterceptor.skip: !authenticated}),
            cancelToken: cancelToken,
          ));

  Future<Object?> put(String path, {Object? body, CancelToken? cancelToken}) =>
      _send(() => _dio.put<Object?>(path, data: body, cancelToken: cancelToken));

  Future<Object?> patch(String path, {Object? body, CancelToken? cancelToken}) =>
      _send(() => _dio.patch<Object?>(path, data: body, cancelToken: cancelToken));

  Future<Object?> delete(String path, {Object? body, CancelToken? cancelToken}) =>
      _send(() => _dio.delete<Object?>(path, data: body, cancelToken: cancelToken));

  void close() => _dio.close();

  Future<Object?> _send(Future<Response<Object?>> Function() request) async {
    try {
      return (await request()).data;
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }
}
```

Add methods (`download`, multipart helpers, `query`) here, not in repositories. See references/advanced.md.

## AuthInterceptor

```dart
// data/network/auth_interceptor.dart
/// Adds the bearer token and refreshes it once on 401, while other failing requests wait.
///
/// [QueuedInterceptor] runs onError calls one at a time, so concurrent 401s don't
/// trigger concurrent refreshes: the first refreshes, the rest see the new token and just retry.
class AuthInterceptor extends QueuedInterceptor {
  AuthInterceptor({
    required TokenStorage tokens,
    required Dio refreshClient,
    required void Function() onSessionExpired,
  })  : _tokens = tokens,
        _client = refreshClient,
        _onSessionExpired = onSessionExpired;

  /// Requests that must not carry or refresh a token: login, register, refresh itself.
  static const skip = 'auth.skip';

  final TokenStorage _tokens;

  /// A Dio without this interceptor, for the refresh call and the retry. Sending either
  /// through the main Dio from inside this QueuedInterceptor deadlocks as soon as it fails:
  /// its error waits in the queue behind the handler that is waiting for it.
  final Dio _client;
  final void Function() _onSessionExpired;

  @override
  Future<void> onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    if (options.extra[skip] != true) {
      final tokens = await _tokens.read();
      if (tokens != null) options.headers['Authorization'] = 'Bearer ${tokens.accessToken}';
    }
    handler.next(options);
  }

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final request = err.requestOptions;
    if (err.response?.statusCode != 401 || request.extra[skip] == true) return handler.next(err);

    final current = await _tokens.read();
    if (current == null) return handler.next(err);

    var tokens = current;
    if (request.headers['Authorization'] == 'Bearer ${current.accessToken}') {
      // Nobody refreshed since this request was sent: we do it.
      try {
        tokens = await _refresh(current.refreshToken);
        await _tokens.write(tokens);
      } on DioException catch (e) {
        // Rejected refresh token: the session is over. A network error keeps the session.
        if (e.response?.statusCode case 400 || 401 || 403) {
          await _tokens.clear();
          _onSessionExpired();
        }
        return handler.next(err);
      }
    }

    try {
      request.headers['Authorization'] = 'Bearer ${tokens.accessToken}';
      if (request.data case final FormData form) request.data = form.clone(); // a FormData is single-use
      handler.resolve(await _client.fetch<Object?>(request));
    } on DioException catch (e) {
      handler.next(e);
    }
  }

  Future<AuthTokens> _refresh(String refreshToken) async {
    final response = await _client.post<Map<String, dynamic>>(
      '/auth/refresh',
      data: {'refresh_token': refreshToken},
      options: Options(extra: {skip: true}),
    );
    return AuthTokens.fromJson(response.data!);
  }
}
```

Adapt `_refresh` to the backend's refresh endpoint and JSON shape.

### What the interceptor needs

```dart
@freezed
abstract class AuthTokens with _$AuthTokens {
  const AuthTokens._();

  const factory AuthTokens({
    @JsonKey(name: 'access_token') required String accessToken,
    @JsonKey(name: 'refresh_token') required String refreshToken,
  }) = _AuthTokens;

  factory AuthTokens.fromJson(Map<String, dynamic> json) => _$AuthTokensFromJson(json);

  @override
  String toString() => 'AuthTokens(***)'; // never log tokens; freezed keeps a hand-written toString
}
```

`AuthTokens` is a freezed class (`freezed_annotation` + `json_annotation`, dev `freezed`/`json_serializable`/`build_runner`, then `dart run build_runner build -d`). Without codegen, hand-write the same class with `==`/`hashCode` and keep the `toString` override.

`TokenStorage` is any class with `Future<AuthTokens?> read()`, `Future<void> write(AuthTokens)` and `Future<void> clear()`. Keep the tokens in secure storage (flutter_secure_storage), not in shared_preferences. Cache them in memory too, because every request reads them. `onSessionExpired` tells the app's auth state that the user is signed out. If `auth-session-skill` is installed, its `TokenStorage` and `AuthRepository.sessionExpired()` fit these exactly.

## RetryInterceptor

```dart
// data/network/retry_interceptor.dart
/// Retries transient failures of idempotent requests with exponential backoff and full jitter.
class RetryInterceptor extends Interceptor {
  RetryInterceptor({
    required Dio dio,
    this.maxAttempts = 3,
    this.baseDelay = const Duration(milliseconds: 400),
    this.maxDelay = const Duration(seconds: 5),
    Random? random,
  })  : _dio = dio,
        _random = random ?? Random();

  /// Set `extra: {RetryInterceptor.force: true}` to retry a POST that is safe to repeat
  /// (e.g. it carries an idempotency key).
  static const force = 'retry.force';
  static const _attemptKey = 'retry.attempt';
  static const _idempotent = {'GET', 'HEAD', 'OPTIONS', 'PUT', 'DELETE'};
  static const _retryStatuses = {408, 429, 502, 503, 504};

  final Dio _dio;
  final int maxAttempts;
  final Duration baseDelay;
  final Duration maxDelay;
  final Random _random;

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    final request = err.requestOptions;
    final attempt = request.extra[_attemptKey] as int? ?? 1;
    if (attempt >= maxAttempts || !_shouldRetry(err)) return handler.next(err);

    await Future<void>.delayed(_delay(attempt, err.response));
    if (request.cancelToken?.isCancelled ?? false) return handler.next(err);
    request.extra[_attemptKey] = attempt + 1;
    if (request.data case final FormData form) request.data = form.clone(); // a FormData is single-use
    try {
      handler.resolve(await _dio.fetch<Object?>(request));
    } on DioException catch (e) {
      handler.next(e);
    }
  }

  bool _shouldRetry(DioException e) {
    final request = e.requestOptions;
    if (!_idempotent.contains(request.method) && request.extra[force] != true) return false;
    return switch (e.type) {
      DioExceptionType.connectionError || DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout => true,
      DioExceptionType.badResponse => _retryStatuses.contains(e.response?.statusCode),
      _ => false,
    };
  }

  Duration _delay(int attempt, Response<Object?>? response) {
    final retryAfter = int.tryParse(response?.headers.value('retry-after') ?? '');
    if (retryAfter != null) return Duration(seconds: retryAfter) > maxDelay ? maxDelay : Duration(seconds: retryAfter);
    final cap = min(maxDelay.inMilliseconds, baseDelay.inMilliseconds * pow(2, attempt - 1)).toInt();
    return Duration(milliseconds: _random.nextInt(cap + 1));
  }
}
```

## createDio

```dart
// data/network/dio_factory.dart
Dio createDio({
  required AppConfig config,
  required TokenStorage tokens,
  required void Function() onSessionExpired,
  HttpClientAdapter? adapter, // tests only
}) {
  final options = BaseOptions(
    baseUrl: config.apiUrl.toString(),
    connectTimeout: const Duration(seconds: 10),
    receiveTimeout: const Duration(seconds: 20),
    headers: {'Accept': 'application/json'},
  );
  final dio = Dio(options);
  final plain = Dio(options); // no auth interceptor: refresh + post-refresh retry
  if (adapter != null) {
    dio.httpClientAdapter = adapter;
    plain.httpClientAdapter = adapter;
  }
  dio.interceptors.addAll([
    AuthInterceptor(tokens: tokens, refreshClient: plain, onSessionExpired: onSessionExpired),
    RetryInterceptor(dio: dio),
    if (config.logHttp)
      LogInterceptor(
        requestHeader: false, // Authorization header
        responseHeader: false,
        requestBody: true,
        responseBody: true,
        logPrint: (line) => log('$line', name: 'http'),
      ),
  ]);
  return dio;
}
```

`createDio` only reads `config.apiUrl` and `config.logHttp`. If the project has no config object, replace the parameter with those two values. If it has build flavors, read them from its existing config.

## Wiring

With get_it:

```dart
// app/di/locator.dart (excerpt)
..registerLazySingleton<ApiClient>(
  () => ApiClient(createDio(
    config: config,
    tokens: locator(),
    // Lazy lookup breaks the cycle AuthRepository -> ApiClient -> interceptor -> AuthRepository.
    onSessionExpired: () => locator<AuthRepository>().sessionExpired(),
  )),
  dispose: (c) => c.close(),
)
```

With other DI, it's the same idea: create the `TokenStorage` first, then `ApiClient(createDio(...))` once, and pass `onSessionExpired` as a closure that looks the auth state holder up lazily. In Riverpod, use `ref.read(authRepositoryProvider).sessionExpired` inside a `Provider<ApiClient>`, with `ref.onDispose(client.close)`.

## Repository mapping

```dart
class TodosRepository {
  TodosRepository({required ApiClient client}) : _client = client;
  final ApiClient _client;

  Future<List<Todo>> fetchTodos({CancelToken? cancelToken}) async {
    try {
      final json = await _client.get('/todos', cancelToken: cancelToken);
      return (json as List).map((e) => Todo.fromJson(e as Map<String, dynamic>)).toList();
    } on ApiException catch (e) {
      throw TodosException(switch (e.type) {
        ApiErrorType.network || ApiErrorType.timeout => TodosFailure.network,
        ApiErrorType.unauthorized => TodosFailure.unauthorized,
        ApiErrorType.notFound => TodosFailure.notFound,
        _ => TodosFailure.unknown,
      }, e);
    }
  }
}
```

Don't catch `SocketException` or `DioException` in repositories: `ApiClient` already turned them into `ApiException`. Malformed JSON (a `TypeError` from a cast) is a bug, so let it reach the crash reporter instead of mapping it to `unknown`.

## Pitfalls checklist

- No timeouts, so requests hang forever on bad networks.
- Refreshing through the main `Dio` inside a `QueuedInterceptor`, which deadlocks.
- A plain `Interceptor` for refresh, so N concurrent 401s cause N refreshes, and rotating refresh tokens invalidate each other and log the user out.
- Logging out on any refresh failure, including offline.
- Retrying POST blindly, which creates duplicate orders or messages.
- Re-sending a `FormData` without `clone()`.
- `DioException` or `Response` leaking into blocs or UI.
- Showing `ApiException.message` (server text, not localized) to users instead of mapping `type`.
- Logging headers or bodies in release builds.
- A new `Dio()` per request, which loses the connection pool, interceptors and config.

## References

- `references/advanced.md`: cancellation from blocs (search, closing pages), uploads and downloads with progress, idempotency keys, field errors from 422, HTTP QUERY, certificate pinning notes, and a second backend.
- `references/testing.md`: `FakeAdapter`, testing `ApiClient` error mapping, the refresh flow (single-flight, rejected, offline, no deadlock), retry policy, and repositories with a mocked `ApiClient`.

Optional, if installed: `auth-session-skill` (secure token storage and the session), `flavors-config-skill` (`AppConfig` per build), `bloc-skill` (repositories and blocs that use this client).
