# Using the official Dart SDK (Flutter)

PocketBase has an official Dart package ([`pocketbase` on pub.dev](https://pub.dev/packages/pocketbase)) that works unchanged with Coronet: the REST and realtime APIs are wire-compatible, so the same `PocketBase` client, services, DTOs and realtime subscriptions talk to either server. This page shows the pieces a Flutter/Dart app needs; a complete, runnable reference is [`tests/dart/bin/smoke.dart`](https://github.com/nimcoronet/coronet/blob/main/tests/dart/bin/smoke.dart), which exercises the typed SDK against both PocketBase and Coronet.

Add the package to `pubspec.yaml` (the smoke test pins `pocketbase: 0.26.0` and `http: ^1.3.0`; the `http` package is used for `MultipartFile` uploads and for downloading file bytes because the SDK only builds file URLs):

```yaml
dependencies:
  pocketbase: ^0.26.0
  http: ^1.3.0
```

## Base URL and first requests

Create a client with the server's base URL (no trailing slash is required). Every service resolves under `/api`:

```dart
import 'package:pocketbase/pocketbase.dart';

final pb = PocketBase('http://127.0.0.1:8090');

// Superusers log in against the _superusers collection.
await pb.collection('_superusers').authWithPassword('admin@example.com', '1234567890');

// Regular app users log in against an auth collection such as users.
final auth = await pb.collection('users').authWithPassword('user@example.com', 'secret123');
print(auth.token);
print(pb.authStore.record?.get<String>('email'));

// Create a collection (base fields use the PocketBase v0.23+ "fields" array).
final users = await pb.collections.getOne('users');
final posts = await pb.collections.create(
  body: {
    'name': 'posts',
    'type': 'base',
    'listRule': '',
    'viewRule': '',
    'createRule': "@request.auth.id != ''",
    'fields': [
      {'name': 'title', 'type': 'text', 'required': true},
      {'name': 'author', 'type': 'relation', 'collectionId': users.id, 'maxSelect': 1},
    ],
  },
);

// List with bound filter parameters, sorting, expansion and field selection.
final list = await pb.collection('posts').getList(
  page: 1,
  perPage: 20,
  filter: pb.filter('title ~ {:title}', {'title': 'hello'}),
  sort: '-created',
  expand: 'author',
  fields: 'id,title,expand.author.email',
);
final record = await pb.collection('posts').create(body: {
  'title': 'Hello',
  'author': pb.authStore.record!.id,
});
await pb.collection('posts').update(record.id, body: {'title': 'Hello again'});
await pb.collection('posts').delete(record.id);
```

Errors are thrown as `ClientException` with `statusCode` and the parsed API error map in `response` (`status`, `message`, `data`). Use `try`/`on ClientException catch (e)` and inspect `e.statusCode` and `e.response`.

## Auth store persistence in Flutter

`pb.authStore` holds the current token and record and is updated automatically by `authWithPassword`, `authRefresh` and the other auth handlers. The default `AuthStore` is in-memory only. In Flutter, pass an `AsyncAuthStore` backed by `shared_preferences` (or any other async storage) to the `PocketBase` constructor so the session survives app restarts:

```dart
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<PocketBase> createPocketBase() async {
  final prefs = await SharedPreferences.getInstance();
  final store = AsyncAuthStore(
    save: (String data) async {
      if (data.isEmpty) {
        await prefs.remove('pb_auth');
      } else {
        await prefs.setString('pb_auth', data);
      }
    },
    initial: prefs.getString('pb_auth'),
  );
  return PocketBase('https://example.com', authStore: store);
}

final pb = await createPocketBase();

// Restore/refresh an existing session at app start:
if (pb.authStore.isValid) {
  await pb.collection('users').authRefresh();
}

// Sign out:
pb.authStore.clear();
```

`AsyncAuthStore` serializes writes through an internal queue, so rapid auth changes do not race. The `onChange` stream on the store fires on every save/clear if your UI needs to react to login/logout.

## Realtime

Record subscriptions use the SDK's SSE client and reconnect automatically. Authenticate the client first if the collection's rules require it:

```dart
final unsubscribe = await pb.collection('posts').subscribe('*', (e) {
  print('${e.action}: ${e.record?.id}');
});

// Later, remove all subscriptions for that collection topic:
await pb.collection('posts').unsubscribe('*');
// (or call the returned UnsubscribeFunc: await unsubscribe();)
```

`subscribe(topic, callback, filter: 'title != ""', expand: 'author')` accepts a `*` wildcard or a specific record id. Use `pb.realtime.subscribe('PB_CONNECT', ...)` for connection lifecycle events.

## Files and thumbnails

Upload files with `http.MultipartFile` in the `files:` argument; the stored filename is on the returned record. `pb.files.getURL` builds absolute URLs (including `thumb:` and `token:` query parameters) but does not download bytes, so use `http.get` for the actual download:

```dart
import 'dart:typed_data';
import 'package:http/http.dart' as http;

final record = await pb.collection('posts').create(
  body: {'title': 'With attachment'},
  files: [
    http.MultipartFile.fromBytes('document', Uint8List.fromList(bytes), filename: 'hello.txt'),
  ],
);
final filename = record.get<String>('document');

final url = pb.files.getURL(record, filename);
final response = await http.get(url);
print(response.bodyBytes);

// Thumbnail URL (for image file fields; thumb sizes must be allowed by the
// field's `thumbs` option or be the built-in 100x100).
final thumbUrl = pb.files.getURL(record, filename, thumb: '100x100');

// Protected file: request a short-lived file token as the signed-in user.
final fileToken = await pb.files.getToken();
final protectedUrl = pb.files.getURL(record, filename, token: fileToken);
final protectedResponse = await http.get(protectedUrl);
```

## Anonymous auth (Coronet extension)

Anonymous sign-in/upgrade is a Coronet-only feature (see [Anonymous auth](../concepts/anonymous-auth.md)). The SDK has no dedicated methods, so call the endpoints with `pb.send` and save the returned auth payload into `pb.authStore`:

```dart
final res = await pb.send<Map<String, dynamic>>(
  '/api/collections/users/auth-anonymous',
  method: 'POST',
);
pb.authStore.save(
  res['token'] as String,
  RecordModel.fromJson(res['record'] as Map<String, dynamic>),
);
// The client is now authenticated as the anonymous user; use it normally.

final up = await pb.send<Map<String, dynamic>>(
  '/api/collections/users/upgrade-anonymous',
  method: 'POST',
  body: {
    'email': 'user@example.com',
    'password': 'secret123',
    'passwordConfirm': 'secret123',
  },
);
pb.authStore.save(
  up['token'] as String,
  RecordModel.fromJson(up['record'] as Map<String, dynamic>),
);
```

The upgraded token is fresh and the old anonymous token is rejected (the record's `tokenKey` rotates); normal `authWithPassword` login works from then on.

## Multi-tenant base URLs

Coronet's multi-tenancy extension exposes each tenant as a complete PocketBase server under its own host or path prefix (see [Multi-tenancy](../concepts/multi-tenancy.md)). No SDK changes are needed — just give `PocketBase` the tenant's base URL:

```dart
// Subdomain mode: tenant "acme" at acme.example.com
final pb = PocketBase('https://acme.example.com');

// Path-prefix mode: tenant "acme" at /t/acme (default prefix /t/)
final pb = PocketBase('https://example.com/t/acme');
```

The SDK appends `/api/...` to the base URL, so auth, file URLs, realtime, batch and errors all resolve inside the tenant. Rows, superusers, settings and files are isolated per tenant.

## See also

- [smoke.dart](https://github.com/nimcoronet/coronet/blob/main/tests/dart/bin/smoke.dart) — working typed-SDK reference used by the smoke test
- [Testing: Dart/Flutter SDK smoke test](../internals/testing.md#dartflutter-sdk-smoke-test)
- [Authentication](../concepts/authentication.md)
- [Record auth API](../api/auth.md)
- [Realtime](../concepts/realtime.md)
- [Files and thumbnails](../concepts/files-and-thumbnails.md)
- [Anonymous auth](../concepts/anonymous-auth.md)
- [Multi-tenancy](../concepts/multi-tenancy.md)
