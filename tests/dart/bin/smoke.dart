// Coronet / PocketBase Dart SDK smoke test.
//
// Uses the official `pocketbase` Dart package (and `http` for multipart
// uploads/raw file downloads) through its typed API:
//
//   - superuser auth, collection create, user create + password auth +
//     authRefresh + authStore contents + listAuthMethods
//   - record CRUD, list with pb.filter/sort/expand/fields/skipTotal,
//     getFullList, getFirstListItem, getOne, update, delete
//   - multipart upload, public download, thumbnail URL, file token for a
//     protected file
//   - realtime subscribe/create event/unsubscribe
//   - batch requests (after enabling settings.batch)
//   - ClientException status/response for a 400 validation error and a 404
//   - health check
//   - anonymous auth (Coronet extension, with --anonymous): pb.send sign-in,
//     authStore.save, token use, upgrade, old token rejected, password login
//
// Usage:
//   dart run bin/smoke.dart --base http://127.0.0.1:8650 --email a@b.co --password secret [--anonymous]
// Positional args (base, email, password) and env vars SMOKE_BASE_URL,
// SMOKE_EMAIL, SMOKE_PASSWORD are also accepted.
//
// Prints one line per check ("OK <name>" / "FAIL <name>: <detail>") and exits
// non-zero if any check failed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:pocketbase/pocketbase.dart';

const String png1x1Base64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

class CheckFailure implements Exception {
  CheckFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

void checkTrue(bool condition, String message) {
  if (!condition) {
    throw CheckFailure(message);
  }
}

bool bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

class SmokeConfig {
  SmokeConfig(this.baseUrl, this.email, this.password, this.anonymous);

  final String baseUrl;
  final String email;
  final String password;
  final bool anonymous;
}

SmokeConfig parseConfig(List<String> args) {
  var base = Platform.environment['SMOKE_BASE_URL'] ?? '';
  var email = Platform.environment['SMOKE_EMAIL'] ?? '';
  var password = Platform.environment['SMOKE_PASSWORD'] ?? '';
  var anonymous = false;
  final positional = <String>[];

  var i = 0;
  while (i < args.length) {
    switch (args[i]) {
      case '--base':
      case '--url':
        if (i + 1 >= args.length) {
          throw ArgumentError('missing value for ${args[i]}');
        }
        base = args[++i];
        break;
      case '--email':
      case '--identity':
        if (i + 1 >= args.length) {
          throw ArgumentError('missing value for ${args[i]}');
        }
        email = args[++i];
        break;
      case '--password':
        if (i + 1 >= args.length) {
          throw ArgumentError('missing value for --password');
        }
        password = args[++i];
        break;
      case '--anonymous':
        anonymous = true;
        break;
      default:
        if (args[i].startsWith('--')) {
          throw ArgumentError('unknown option ${args[i]}');
        }
        positional.add(args[i]);
        break;
    }
    i++;
  }

  if (base.isEmpty && positional.isNotEmpty) base = positional.removeAt(0);
  if (email.isEmpty && positional.isNotEmpty) email = positional.removeAt(0);
  if (password.isEmpty && positional.isNotEmpty) {
    password = positional.removeAt(0);
  }

  if (base.trim().isEmpty || email.trim().isEmpty || password.isEmpty) {
    throw ArgumentError(
      'usage: dart run bin/smoke.dart --base URL --email EMAIL '
      '--password PASSWORD [--anonymous] '
      '(or SMOKE_BASE_URL / SMOKE_EMAIL / SMOKE_PASSWORD env vars)',
    );
  }

  return SmokeConfig(base.trim().replaceFirst(RegExp(r'/+$'), ''), email,
      password, anonymous);
}

Future<void> main(List<String> args) async {
  final SmokeConfig cfg;
  try {
    cfg = parseConfig(args);
  } catch (e) {
    stderr.writeln('ERROR: $e');
    exit(2);
  }

  final runner = SmokeRunner(cfg);
  final failed = await runner.run();
  if (failed > 0) {
    stdout.writeln('FAILED $failed check(s)');
    exit(1);
  }
}

class SmokeRunner {
  SmokeRunner(this.cfg) : pb = PocketBase(cfg.baseUrl) {
    userPb = PocketBase(cfg.baseUrl);
  }

  final SmokeConfig cfg;
  final PocketBase pb;
  late final PocketBase userPb;

  final String userEmail = 'dart-smoke-user@example.com';
  final String userPassword = 'smoke-password-123';
  final String collectionName = 'dart_smoke_items';
  final String upgradedEmail = 'dart-smoke-upgraded@example.com';

  var superToken = '';
  var userToken = '';
  var collectionId = '';
  var userId = '';
  var recA = '';
  var recB = '';
  var recC = '';
  var fileRecId = '';
  var publicFileName = '';
  var protectedFileName = '';

  var anonToken = '';
  var anonRecordId = '';
  var anonRecordJson = <String, dynamic>{};
  var upgradedToken = '';

  var failures = 0;

  Future<void> check(String name, Future<void> Function() block) async {
    try {
      await block();
      stdout.writeln('OK $name');
    } catch (e) {
      failures++;
      final detail = e.toString().replaceAll('\n', ' ');
      stdout.writeln('FAIL $name: $detail');
    }
  }

  Future<int> run() async {
    await check('superuser_auth', superuserAuth);
    await check('collection_create', createCollection);
    await check('user_create', createUser);
    await check('user_auth_password', authUserPassword);
    await check('auth_store', checkAuthStore);
    await check('auth_refresh', refreshToken);
    await check('list_auth_methods', listAuthMethods);
    await check('record_create', createRecords);
    await check('list_filter_sort_expand_fields', listFiltered);
    await check('list_pagination', listPagination);
    await check('list_skip_total', listSkipTotal);
    await check('get_full_list', fullList);
    await check('get_first_list_item', firstListItem);
    await check('record_view', viewRecord);
    await check('record_update', updateRecord);
    await check('multipart_upload_download', uploadAndDownload);
    await check('file_thumbnail', fileThumbnail);
    await check('protected_file_token', protectedFileToken);
    await check('realtime', realtime);
    await check('batch_request', batchRequest);
    await check('record_delete', deleteRecord);
    await check('validation_error', validationError);
    await check('not_found_error', notFoundError);
    await check('health_check', healthCheck);
    if (cfg.anonymous) {
      await check('anonymous_auth', anonymousAuth);
      await check('anonymous_use_token', anonymousUseToken);
      await check('anonymous_upgrade', anonymousUpgrade);
      await check('anonymous_old_token_rejected', anonymousOldTokenRejected);
      await check('anonymous_password_login', anonymousPasswordLogin);
    }
    return failures;
  }

  Future<void> superuserAuth() async {
    final auth = await pb
        .collection('_superusers')
        .authWithPassword(cfg.email, cfg.password);
    superToken = auth.token;
    checkTrue(superToken.isNotEmpty, 'empty superuser token');
    checkTrue(auth.record.id.isNotEmpty, 'missing superuser record id');
    checkTrue(auth.record.collectionName == '_superusers',
        'collectionName != _superusers: ${auth.record.collectionName}');
    checkTrue(pb.authStore.token == superToken,
        'authStore.token not updated by authWithPassword');
    checkTrue(pb.authStore.record?.id == auth.record.id,
        'authStore.record id mismatch');
  }

  Future<void> createCollection() async {
    final usersCollection = await pb.collections.getOne('users');
    final usersCollectionId = usersCollection.id;
    checkTrue(usersCollectionId.isNotEmpty, 'empty users collection id');

    final created = await pb.collections.create(
      body: {
        'name': collectionName,
        'type': 'base',
        'listRule': '',
        'viewRule': '',
        'createRule': "@request.auth.id != ''",
        'updateRule': "@request.auth.id != ''",
        'deleteRule': "@request.auth.id != ''",
        'fields': [
          {
            'name': 'title',
            'type': 'text',
            'required': true,
          },
          {'name': 'count', 'type': 'number'},
          {'name': 'active', 'type': 'bool'},
          {
            'name': 'status',
            'type': 'select',
            'values': ['draft', 'published'],
            'maxSelect': 1,
          },
          {
            'name': 'owner',
            'type': 'relation',
            'collectionId': usersCollectionId,
            'maxSelect': 1,
          },
          {
            'name': 'doc',
            'type': 'file',
            'maxSelect': 1,
            'maxSize': 100000,
            'thumbs': ['50x50'],
          },
          {
            'name': 'secret',
            'type': 'file',
            'maxSelect': 1,
            'maxSize': 100000,
            'protected': true,
          },
          {'name': 'meta', 'type': 'json', 'maxSize': 10000},
          {'name': 'due', 'type': 'date'},
        ],
      },
    );
    collectionId = created.id;
    checkTrue(collectionId.isNotEmpty, 'empty collection id');
    checkTrue(created.name == collectionName, 'collection name mismatch');
    final names = created.fields.map((f) => f.name).toList();
    const expected = [
      'title',
      'count',
      'active',
      'status',
      'owner',
      'doc',
      'secret',
      'meta',
      'due',
    ];
    for (final name in expected) {
      checkTrue(names.contains(name), 'missing field $name in $names');
    }
  }

  Future<void> createUser() async {
    // Guest sign-up on the default users collection.
    final rec = await userPb.collection('users').create(
      body: {
        'email': userEmail,
        'password': userPassword,
        'passwordConfirm': userPassword,
        'name': 'Dart Smoke',
      },
    );
    userId = rec.id;
    checkTrue(userId.isNotEmpty, 'empty user id');
    checkTrue(rec.get<String>('name') == 'Dart Smoke', 'user name mismatch');
  }

  Future<void> authUserPassword() async {
    final auth = await userPb
        .collection('users')
        .authWithPassword(userEmail, userPassword);
    userToken = auth.token;
    checkTrue(userToken.isNotEmpty, 'empty user token');
    checkTrue(auth.record.id == userId,
        'auth record id mismatch: ${auth.record.id} != $userId');
    checkTrue(auth.record.get<String>('email') == userEmail,
        'auth record email mismatch');
  }

  Future<void> checkAuthStore() async {
    checkTrue(userPb.authStore.token.isNotEmpty, 'authStore.token is empty');
    checkTrue(userPb.authStore.token == userToken,
        'authStore.token does not match the auth response token');
    checkTrue(userPb.authStore.isValid, 'authStore.isValid is false');
    final record = userPb.authStore.record;
    checkTrue(record != null, 'authStore.record is null');
    checkTrue(record!.id == userId, 'authStore.record id mismatch');
    checkTrue(record.collectionName == 'users',
        'authStore.record collectionName != users: ${record.collectionName}');
    checkTrue(record.get<String>('email') == userEmail,
        'authStore.record email mismatch');
    checkTrue(record.get<String>('name') == 'Dart Smoke',
        'authStore.record name mismatch');
  }

  Future<void> refreshToken() async {
    final oldToken = userPb.authStore.token;
    final auth = await userPb.collection('users').authRefresh();
    userToken = auth.token;
    checkTrue(auth.token.isNotEmpty, 'empty refreshed token');
    checkTrue(auth.record.id == userId, 'refreshed record id mismatch');
    checkTrue(userPb.authStore.token == auth.token,
        'authStore.token not updated by authRefresh');
    checkTrue(userPb.authStore.record?.id == userId,
        'authStore.record id mismatch after refresh');
    // The token may be byte-identical when refreshed within the same second,
    // so only check it is a valid replacement.
    if (oldToken.isNotEmpty) {
      checkTrue(userPb.authStore.isValid, 'refreshed token invalid');
    }
  }

  Future<void> listAuthMethods() async {
    final methods = await userPb.collection('users').listAuthMethods();
    checkTrue(methods.password.enabled, 'password auth method disabled');
    checkTrue(methods.password.identityFields.contains('email'),
        'email missing from password identityFields: '
        '${methods.password.identityFields}');
  }

  Future<void> createRecords() async {
    Future<String> create(
      String title,
      int count,
      bool active,
      String status,
      String tag,
      String due,
    ) async {
      final rec = await userPb.collection(collectionName).create(
        body: {
          'title': title,
          'count': count,
          'active': active,
          'status': status,
          'owner': userId,
          'meta': {'tag': tag, 'rank': count},
          'due': due,
        },
      );
      checkTrue(rec.id.isNotEmpty, 'empty record id');
      checkTrue(rec.get<String>('title') == title, 'title mismatch');
      checkTrue(rec.get<int>('count') == count, 'count mismatch');
      checkTrue(rec.get<bool>('active') == active, 'active mismatch');
      checkTrue(rec.get<String>('status') == status, 'status mismatch');
      checkTrue(rec.get<String>('owner') == userId, 'owner mismatch');
      checkTrue(rec.get<String>('meta.tag') == tag, 'meta.tag mismatch');
      checkTrue(rec.get<int>('meta.rank') == count, 'meta.rank mismatch');
      checkTrue(rec.get<String>('due') == due, 'due mismatch');
      return rec.id;
    }

    recA = await create('alpha', 1, true, 'published', 'alpha',
        '2026-01-02 03:04:05.000Z');
    recB = await create('beta', 2, false, 'draft', 'beta',
        '2026-02-03 04:05:06.000Z');
    recC = await create('gamma', 3, true, 'published', 'gamma',
        '2026-03-04 05:06:07.000Z');
    checkTrue(recA.isNotEmpty && recB.isNotEmpty && recC.isNotEmpty,
        'empty record id');
  }

  Future<void> listFiltered() async {
    final filter = pb.filter('count >= {:min}', {'min': 2});
    final result = await userPb.collection(collectionName).getList(
          page: 1,
          perPage: 10,
          filter: filter,
          sort: '-count',
          expand: 'owner',
          fields: 'id,title,count,expand.owner.email',
        );
    checkTrue(result.totalItems == 2,
        'totalItems expected 2 got ${result.totalItems}');
    checkTrue(result.page == 1, 'page expected 1');
    checkTrue(result.items.length == 2,
        'expected 2 items got ${result.items.length}');
    final first = result.items[0];
    final second = result.items[1];
    checkTrue(first.get<String>('title') == 'gamma',
        'first item expected gamma got ${first.get<String>('title')}');
    checkTrue(second.get<String>('title') == 'beta',
        'second item expected beta got ${second.get<String>('title')}');
    checkTrue(first.get<int>('count') == 3, 'first count expected 3');
    // ?fields= must pick only the requested keys (plus expand)
    checkTrue(!first.toJson().containsKey('active'),
        "fields picker leaked 'active'");
    checkTrue(!first.toJson().containsKey('owner'),
        "fields picker leaked 'owner'");
    final ownerEmail = first.get<String>('expand.owner.email');
    checkTrue(ownerEmail == userEmail,
        'expanded owner email mismatch: $ownerEmail');
  }

  Future<void> listPagination() async {
    final page1 = await userPb
        .collection(collectionName)
        .getList(page: 1, perPage: 2, sort: 'count');
    checkTrue(page1.totalItems == 3,
        'totalItems expected 3 got ${page1.totalItems}');
    checkTrue(page1.totalPages == 2,
        'totalPages expected 2 got ${page1.totalPages}');
    checkTrue(page1.perPage == 2, 'perPage expected 2');
    final titles1 = page1.items.map((r) => r.get<String>('title')).toList();
    checkTrue(
        titles1.join(',') == 'alpha,beta',
        'page 1 expected [alpha, beta] got '
        '$titles1');

    final page2 = await userPb
        .collection(collectionName)
        .getList(page: 2, perPage: 2, sort: 'count');
    final titles2 = page2.items.map((r) => r.get<String>('title')).toList();
    checkTrue(titles2.join(',') == 'gamma',
        'page 2 expected [gamma] got $titles2');
  }

  Future<void> listSkipTotal() async {
    final result = await userPb
        .collection(collectionName)
        .getList(page: 1, perPage: 2, sort: 'count', skipTotal: true);
    checkTrue(result.totalItems == -1,
        'skipTotal totalItems expected -1 got ${result.totalItems}');
    checkTrue(result.totalPages == -1,
        'skipTotal totalPages expected -1 got ${result.totalPages}');
    checkTrue(result.items.length == 2,
        'skipTotal expected 2 items got ${result.items.length}');
  }

  Future<void> fullList() async {
    final items =
        await userPb.collection(collectionName).getFullList(batch: 2, sort: 'count');
    checkTrue(items.length == 3,
        'getFullList expected 3 items got ${items.length}');
    final titles = items.map((r) => r.get<String>('title')).toList();
    checkTrue(titles.join(',') == 'alpha,beta,gamma',
        'getFullList expected [alpha, beta, gamma] got $titles');
  }

  Future<void> firstListItem() async {
    final filter = pb.filter('title = {:title}', {'title': 'beta'});
    final rec = await userPb
        .collection(collectionName)
        .getFirstListItem(filter, expand: 'owner');
    checkTrue(rec.id == recB,
        'getFirstListItem id expected $recB got ${rec.id}');
    checkTrue(rec.get<String>('title') == 'beta',
        'getFirstListItem title mismatch');
    checkTrue(rec.get<String>('expand.owner.email') == userEmail,
        'getFirstListItem expanded owner mismatch');
  }

  Future<void> viewRecord() async {
    final guest = PocketBase(cfg.baseUrl);
    final rec = await guest.collection(collectionName).getOne(recA);
    checkTrue(rec.id == recA, 'record id mismatch');
    checkTrue(rec.get<String>('title') == 'alpha', 'title mismatch');
    checkTrue(rec.get<int>('count') == 1, 'count mismatch');
    checkTrue(rec.get<bool>('active'), 'active mismatch');
    checkTrue(rec.get<String>('owner') == userId, 'owner mismatch');
  }

  Future<void> updateRecord() async {
    final rec = await userPb.collection(collectionName).update(
      recA,
      body: {
        'title': 'alpha updated',
        'count': 10,
        'active': false,
      },
    );
    checkTrue(rec.get<String>('title') == 'alpha updated',
        'updated title mismatch');
    checkTrue(rec.get<int>('count') == 10, 'updated count mismatch');
    checkTrue(!rec.get<bool>('active'), 'updated active mismatch');
  }

  Future<void> uploadAndDownload() async {
    final publicBytes = base64Decode(png1x1Base64);
    final secretBytes = utf8.encode('top secret Dart smoke bytes\n');
    final rec = await userPb.collection(collectionName).create(
      body: {
        'title': 'file record',
        'count': 5,
        'active': true,
        'owner': userId,
        'status': 'draft',
      },
      files: [
        http.MultipartFile.fromBytes('doc', publicBytes, filename: 'pixel.png'),
        http.MultipartFile.fromBytes('secret', secretBytes,
            filename: 'secret.txt'),
      ],
    );
    fileRecId = rec.id;
    checkTrue(fileRecId.isNotEmpty, 'empty uploaded record id');
    checkTrue(rec.get<String>('title') == 'file record',
        'multipart title mismatch');
    checkTrue(rec.get<int>('count') == 5, 'multipart count mismatch');
    checkTrue(rec.get<bool>('active'), 'multipart active mismatch');
    publicFileName = rec.get<String>('doc');
    protectedFileName = rec.get<String>('secret');
    checkTrue(publicFileName.isNotEmpty, 'stored doc filename empty');
    checkTrue(protectedFileName.isNotEmpty, 'stored secret filename empty');

    final url = pb.files.getURL(rec, publicFileName);
    final resp = await http.get(url);
    checkTrue(resp.statusCode == 200,
        'GET public file expected 200 got ${resp.statusCode}');
    checkTrue(bytesEqual(resp.bodyBytes, publicBytes),
        'downloaded public bytes differ from uploaded bytes');
  }

  Future<void> fileThumbnail() async {
    checkTrue(fileRecId.isNotEmpty, 'no uploaded record');
    final rec = await pb.collection(collectionName).getOne(fileRecId);
    final thumbUrl = pb.files.getURL(rec, publicFileName, thumb: '50x50');
    checkTrue(thumbUrl.toString().contains('thumb=50x50'),
        'thumbnail url missing thumb param: $thumbUrl');
    final resp = await http.get(thumbUrl);
    checkTrue(resp.statusCode == 200,
        'GET thumbnail expected 200 got ${resp.statusCode}');
    checkTrue(resp.bodyBytes.isNotEmpty, 'thumbnail response is empty');
    final contentType = resp.headers['content-type'] ?? '';
    checkTrue(contentType.startsWith('image/png'),
        'thumbnail content-type expected image/png got $contentType');
  }

  Future<void> protectedFileToken() async {
    checkTrue(fileRecId.isNotEmpty, 'no uploaded record');
    final fileToken = await userPb.files.getToken();
    checkTrue(fileToken.isNotEmpty, 'empty file token');
    final rec = await pb.collection(collectionName).getOne(fileRecId);

    // The test collection's viewRule is public, so PocketBase's protected-file
    // check also allows tokenless requests; the token URL itself is what this
    // check verifies.
    final withTokenUrl =
        pb.files.getURL(rec, protectedFileName, token: fileToken);
    final withToken = await http.get(withTokenUrl);
    checkTrue(withToken.statusCode == 200,
        'GET protected file with token expected 200 got '
        '${withToken.statusCode}');
    final expected = utf8.encode('top secret Dart smoke bytes\n');
    checkTrue(bytesEqual(withToken.bodyBytes, expected),
        'downloaded protected bytes differ');
  }

  Future<void> realtime() async {
    final completer = Completer<RecordSubscriptionEvent>();
    await pb.collection(collectionName).subscribe('*', (e) {
      if (e.action == 'create' && !completer.isCompleted) {
        completer.complete(e);
      }
    });
    try {
      final created = await pb.collection(collectionName).create(
        body: {
          'title': 'realtime event',
          'count': 42,
          'active': true,
          'owner': userId,
          'status': 'draft',
        },
      );
      final event = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw CheckFailure('timed out waiting for realtime create event'),
      );
      checkTrue(event.action == 'create', 'event action mismatch');
      final eventRecord = event.record;
      checkTrue(eventRecord != null, 'event record is null');
      checkTrue(eventRecord!.id == created.id, 'event record id mismatch');
      checkTrue(eventRecord.get<String>('title') == 'realtime event',
          'event record title mismatch');
      checkTrue(eventRecord.get<int>('count') == 42,
          'event record count mismatch');
    } finally {
      await pb.collection(collectionName).unsubscribe('*');
    }
  }

  Future<void> batchRequest() async {
    final settings = await pb.settings.update(body: {
      'batch': {'enabled': true},
    });
    final batchSettings = settings['batch'];
    checkTrue(batchSettings is Map && batchSettings['enabled'] == true,
        'batch.enabled not true: $batchSettings');

    final batch = pb.createBatch();
    batch.collection(collectionName).create(body: {
      'title': 'batch created',
      'count': 50,
      'active': true,
      'owner': userId,
      'status': 'draft',
    });
    batch.collection(collectionName).update(recC, body: {'count': 30});
    batch.collection(collectionName).delete(recB);
    final results = await batch.send();
    checkTrue(results.length == 3, 'batch expected 3 results got ${results.length}');
    checkTrue(results[0].status == 200,
        'batch[0] status expected 200 got ${results[0].status}');
    final body0 = results[0].body as Map<String, dynamic>;
    checkTrue(body0['title'] == 'batch created',
        'batch[0] body title mismatch: ${body0['title']}');
    checkTrue(results[1].status == 200,
        'batch[1] status expected 200 got ${results[1].status}');
    final body1 = results[1].body as Map<String, dynamic>;
    checkTrue((body1['count'] as num).toInt() == 30,
        'batch[1] body count mismatch: ${body1['count']}');
    checkTrue(results[2].status == 204,
        'batch[2] status expected 204 got ${results[2].status}');
    checkTrue(results[2].body == null, 'batch[2] body expected null');

    try {
      await userPb.collection(collectionName).getOne(recB);
      throw CheckFailure('batch delete effect: record still exists');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 404,
          'batch delete effect expected 404 got ${e.statusCode}');
    }
    final updated = await userPb.collection(collectionName).getOne(recC);
    checkTrue(updated.get<int>('count') == 30,
        'batch update not applied: ${updated.get<int>('count')}');
  }

  Future<void> deleteRecord() async {
    await userPb.collection(collectionName).delete(recA);
    try {
      await pb.collection(collectionName).getOne(recA);
      throw CheckFailure('GET deleted record did not return 404');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 404,
          'GET deleted record expected 404 got ${e.statusCode}');
    }
  }

  Future<void> validationError() async {
    try {
      await userPb.collection(collectionName).create(body: {
        'count': 1,
      });
      throw CheckFailure('validation error request unexpectedly succeeded');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 400,
          'validation error expected status 400 got ${e.statusCode}');
      checkTrue(e.response['status'] == 400,
          'validation error response.status != 400: ${e.response['status']}');
      final message = e.response['message'];
      checkTrue(message is String && message.isNotEmpty,
          'validation error missing message: $message');
      final data = e.response['data'];
      checkTrue(data is Map<String, dynamic>,
          'validation error data is not an object: $data');
      final titleError = (data as Map<String, dynamic>)['title'];
      checkTrue(titleError is Map,
          'validation error data.title missing: $data');
      checkTrue((titleError as Map)['code'] == 'validation_required',
          'validation error data.title.code expected validation_required got '
          '${titleError['code']}');
    }
  }

  Future<void> notFoundError() async {
    try {
      await userPb.collection(collectionName).getOne('missingrecordid');
      throw CheckFailure('404 request unexpectedly succeeded');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 404,
          'not found expected status 404 got ${e.statusCode}');
      checkTrue(e.response['status'] == 404,
          'not found response.status != 404: ${e.response['status']}');
      final message = e.response['message'];
      checkTrue(message is String && message.isNotEmpty,
          'not found missing message: $message');
      checkTrue(e.response['data'] is Map,
          'not found response.data is not an object: ${e.response['data']}');
    }
  }

  Future<void> healthCheck() async {
    final health = await pb.health.check();
    checkTrue(health.code == 200, 'health code expected 200 got ${health.code}');
    checkTrue(health.message == 'API is healthy.',
        'health message mismatch: ${health.message}');
  }

  Future<void> anonymousAuth() async {
    final anonPb = PocketBase(cfg.baseUrl);
    final res = await anonPb.send('/api/collections/users/auth-anonymous',
        method: 'POST');
    checkTrue(res is Map<String, dynamic>,
        'auth-anonymous response is not an object: $res');
    final map = res as Map<String, dynamic>;
    anonToken = map['token'] as String;
    checkTrue(anonToken.isNotEmpty, 'empty anonymous token');
    anonRecordJson = map['record'] as Map<String, dynamic>;
    final record = RecordModel.fromJson(anonRecordJson);
    anonPb.authStore.save(anonToken, record);
    anonRecordId = record.id;
    checkTrue(anonRecordId.isNotEmpty, 'empty anonymous record id');
    checkTrue(record.get<bool>('anonymous'), 'anonymous field not true');
    checkTrue(record.get<String>('email').isEmpty,
        'anonymous email should be empty');
    checkTrue(anonPb.authStore.token == anonToken,
        'authStore.token not saved');
    checkTrue(anonPb.authStore.record?.id == anonRecordId,
        'authStore.record not saved');
    // Keep the client for the next check.
    _anonPb = anonPb;
  }

  PocketBase? _anonPb;

  Future<void> anonymousUseToken() async {
    checkTrue(anonToken.isNotEmpty, 'no anonymous token');
    final client = _anonPb ?? PocketBase(cfg.baseUrl);
    if (_anonPb == null) {
      client.authStore.save(anonToken, RecordModel.fromJson(anonRecordJson));
    }
    final rec = await client.collection('users').getOne(anonRecordId);
    checkTrue(rec.id == anonRecordId, 'anonymous record id mismatch');
    checkTrue(rec.get<bool>('anonymous'), 'anonymous flag not true');
    final refreshed = await client.collection('users').authRefresh();
    checkTrue(refreshed.record.id == anonRecordId,
        'anonymous authRefresh id mismatch');
    checkTrue(refreshed.record.get<bool>('anonymous'),
        'anonymous flag not true after refresh');
    _anonPb = client;
  }

  Future<void> anonymousUpgrade() async {
    checkTrue(anonToken.isNotEmpty, 'no anonymous token');
    final client = _anonPb ?? PocketBase(cfg.baseUrl);
    if (_anonPb == null) {
      client.authStore.save(anonToken, RecordModel.fromJson(anonRecordJson));
    }
    final newPassword = 'upgraded-password-123';
    final res = await client.send('/api/collections/users/upgrade-anonymous',
        method: 'POST',
        body: {
          'email': upgradedEmail,
          'password': newPassword,
          'passwordConfirm': newPassword,
        });
    checkTrue(res is Map<String, dynamic>,
        'upgrade-anonymous response is not an object: $res');
    final map = res as Map<String, dynamic>;
    upgradedToken = map['token'] as String;
    checkTrue(upgradedToken.isNotEmpty, 'empty upgraded token');
    checkTrue(upgradedToken != anonToken,
        'upgraded token should differ from anonymous token');
    final record = RecordModel.fromJson(map['record'] as Map<String, dynamic>);
    client.authStore.save(upgradedToken, record);
    checkTrue(record.id == anonRecordId, 'upgraded record id changed');
    checkTrue(!record.get<bool>('anonymous'), 'anonymous flag not cleared');
    checkTrue(record.get<String>('email') == upgradedEmail,
        'upgraded email mismatch');
    _anonPb = client;
  }

  Future<void> anonymousOldTokenRejected() async {
    checkTrue(anonToken.isNotEmpty, 'no anonymous token');
    final oldRecord = RecordModel.fromJson(anonRecordJson);
    final oldPb = PocketBase(cfg.baseUrl)
      ..authStore.save(anonToken, oldRecord);
    try {
      await oldPb.collection('users').getOne(anonRecordId);
      throw CheckFailure('old anonymous token unexpectedly usable');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 401,
          'GET with old anonymous token expected 401 got ${e.statusCode}');
    }

    final oldRefreshPb = PocketBase(cfg.baseUrl)
      ..authStore.save(anonToken, oldRecord);
    try {
      await oldRefreshPb.collection('users').authRefresh();
      throw CheckFailure('auth-refresh with old anonymous token succeeded');
    } on ClientException catch (e) {
      checkTrue(e.statusCode == 401,
          'auth-refresh with old anonymous token expected 401 got '
          '${e.statusCode}');
    }
  }

  Future<void> anonymousPasswordLogin() async {
    final newPassword = 'upgraded-password-123';
    final passwordPb = PocketBase(cfg.baseUrl);
    final auth = await passwordPb
        .collection('users')
        .authWithPassword(upgradedEmail, newPassword);
    checkTrue(auth.token.isNotEmpty, 'empty password login token');
    checkTrue(auth.record.id == anonRecordId,
        'password login record id mismatch');
    checkTrue(!auth.record.get<bool>('anonymous'),
        'logged in record still anonymous');
    checkTrue(auth.token != anonToken,
        'password login returned the old anonymous token');
    final rec = await passwordPb.collection('users').getOne(anonRecordId);
    checkTrue(rec.id == anonRecordId, 'password login token unusable');
  }
}
