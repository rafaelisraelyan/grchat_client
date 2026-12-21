// Windows Debug loopback fixture only. Build separately, never imported by the app.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/chat_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/client_request_id.dart';
import 'package:grchat_client/src/secure/secure_dm.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:path_provider_windows/path_provider_windows.dart';
import 'package:shared_preferences_windows/shared_preferences_windows.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

const root = String.fromEnvironment('GRCHAT_FEATURE_FIXTURE');
typedef Json = Map<String, dynamic>;
void check(bool valid, String what) {
  if (!valid) throw StateError(what);
}

void record(Json row) => File('$root/restart.jsonl').writeAsStringSync(
  '${jsonEncode({'pid': pid, 'rss': ProcessInfo.currentRss, ...row})}\n',
  flush: true,
  mode: FileMode.append,
);

class _PrivateRoot extends PathProviderWindows {
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _IsolatedProfile extends PathProviderPlatform {
  _IsolatedProfile(this.name);
  final String name;
  @override
  Future<String?> getApplicationSupportPath() async =>
      (await Directory('$root/$name').create(recursive: true)).path;
}

class _Transport extends GrchatConnection {
  _Transport(String ca) : super(devCaPath: ca);
  bool drop = false;
  int commits = 0;
  @override
  Future<Json> request(
    String type, {
    String? reqId,
    Json fields = const {},
  }) async {
    final reply = await super.request(type, reqId: reqId, fields: fields);
    if (type == 'file_offer') record({'offer': true});
    if (const {'message_sent', 'post_schedule_saved'}.contains(reply['type'])) {
      commits++;
      record({
        'verified': type,
        'dropped': drop,
        'message': reply['message_id'],
        'id':
            fields['request_id'] ??
            fields['file_ids'] ??
            fields['file_id'] ??
            fields['schedule_id'],
      });
      if (drop) {
        if (commits == 6) exit(91); // own test runner, no shutdown hooks
        throw TimeoutException('test: ack withheld from the repository');
      }
    }
    return reply;
  }
}

Future<void> main() async {
  if (!kDebugMode ||
      !Platform.isWindows ||
      !RegExp(r'^D:/G3F/w/restart[0-9]+$').hasMatch(root)) {
    return;
  }
  WidgetsFlutterBinding.ensureInitialized();
  SharedPreferencesStorePlatform.instance = SharedPreferencesWindows()
    ..pathProvider = _PrivateRoot();
  try {
    await exercise();
    record({'pass': true});
    exit(0);
  } catch (e, s) {
    record({
      'failed': e.runtimeType.toString(),
      'line': s.toString().split('\n').take(3).toList(),
      if (e is GrchatException) 'code': e.code,
      if (e is StateError) 'check': e.message,
    });
    exit(92);
  }
}

Future<void> exercise() async {
  final fixture =
      jsonDecode(await File('$root/ready.json').readAsString()) as Json;
  final connection = _Transport(fixture['ca'] as String);
  final plan = File('$root/plan.json');
  final fresh = !await plan.exists();
  await connection.connect('127.0.0.1', fixture['ports']['A'] as int);
  final auth = AuthRepository(connection);
  final tag = root.split('restart').last;
  final nick = 'Rerun$tag';
  final peer = 'Reader$tag';
  final testPassword = 'R3-fixture-only-$tag';
  if (fresh) {
    for (final n in [nick, peer]) {
      final email = '$n@fixture.invalid'.toLowerCase();
      await auth.register(nick: n, email: email, password: testPassword);
      final mail = File(fixture['mail'] as String);
      for (int i = 0; i < 100; i++) {
        if (await mail.exists()) {
          final codes = (await mail.readAsLines()).where(
            (l) => l.startsWith('$email\t'),
          );
          if (codes.isNotEmpty) {
            await auth.verifyEmail(
              email: email,
              code: codes.last.split('\t').last.trim(),
            );
            break;
          }
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
  final session = await auth.login(login: nick, password: testPassword);
  final repo = ChatRepository(connection, session);
  final scope = await repo.openDm(peer);
  final prefs = await SharedPreferences.getInstance();
  final api = FileApi(
    connection,
    session,
    recovery: () => true,
    transfers: () => true,
  );
  final done = File('$root/mls.pending');
  Future<void> secure(bool resume) async {
    final other = _Transport(fixture['ca'] as String);
    await other.connect('127.0.0.1', fixture['ports']['A'] as int);
    final reader = await AuthRepository(other)
        .login(login: peer, password: testPassword);
    final marker = 'private-fixture-$tag';
    Future<SecureDm> open(bool primary) async {
      final current = primary ? session : reader;
      final wire = primary ? connection : other;
      return SecureDm.open(
        serverId: 'fixture-$tag',
        accountId: current.userId,
        dmId: scope,
        exchangeEnabled: true,
        request: (type, fields) async {
          check(!jsonEncode(fields).contains(marker), 'unexpected cleartext');
          final result = await wire.request(
            type,
            fields: {...fields, 'session_token': current.token},
          );
          if (result['type'] == 'error') {
            throw GrchatException(result['code'] as String);
          }
          if (type == 'secure_send' && fields['kind'] == 'app') {
            record({
              'secureAck': fields['op_id'],
              'seq': result['seq'],
              'digest': sha256
                  .convert(base64Decode(fields['payload'] as String))
                  .toString(),
              'resume': resume,
            });
            if (!resume) {
              await done.writeAsString('reopen', flush: true);
              exit(93); // The MLS repository has not received the receipt.
            }
          }
          return result;
        },
      );
    }

    void select(bool sender) {
      PathProviderPlatform.instance = _IsolatedProfile(
        sender ? 'first' : 'second',
      );
    }

    select(true);
    final a = await open(true);
    select(false);
    final b = await open(false);
    if (!resume) {
      select(true);
      await a.register();
      select(false);
      await b.register();
      select(true);
      await a.sync();
      await a.verifyPeer(b.localFingerprint!);
      select(false);
      await b.verifyPeer(a.localFingerprint!);
      select(true);
      await a.sync();
      check(
        a.phase == SecurePhase.protected && b.phase == SecurePhase.protected,
        'verify both',
      );
      await Future<void>.delayed(const Duration(seconds: 11));
      await a.send(marker);
      throw StateError('missing forced exit');
    }
    for (final dm in [a, b]) {
      check(
        dm.phase == SecurePhase.protected &&
            !dm.pending &&
            dm.messages.single.text == marker,
        'single MLS echo and delivery',
      );
      select(identical(dm, a));
      await dm.close();
    }
    record({'mlsDeliveries': 1, 'mlsEchoes': 1, 'pending': false});
  }

  if (await done.exists()) {
    await secure(true);
    return;
  }
  final sources = <AttachmentSource>[];
  for (final entry in {
    'route.jpg': 'image/jpeg',
    'route.png': 'image/png',
    'route.mp4': 'video/mp4',
    'radio.m4a': 'audio/mp4',
    'report.txt': 'text/plain',
  }.entries) {
    final f = File('$root/input/${entry.key}');
    sources.add((
      name: entry.key,
      length: await f.length(),
      mime: entry.value,
      digest: await sha256.bind(f.openRead()).single,
      open: () => f.openRead(),
    ));
  }
  if (fresh) {
    final channel = await connection.request(
      'create_channel',
      fields: {
        'session_token': session.token,
        'name': 'R3 fixture',
        'channel_type': 'broadcast',
        'alias': 'r3restore$tag',
        'is_private': true,
      },
    );
    check(channel['channel_id'] != null, 'channel');
    await plan.writeAsString(
      jsonEncode({
        'feed': channel['channel_id'],
        'date': DateTime.now()
            .toUtc()
            .add(const Duration(hours: 1))
            .toIso8601String(),
        'schedule': newClientRequestId(),
      }),
      flush: true,
    );
    bool active = true;
    try {
      await api.uploadFiles(
        dmId: scope,
        text: 'cancel',
        files: sources,
        active: () => active,
        onProgress: (v) {
          active = false;
        },
      );
      throw StateError('cancel expected');
    } on MediaTransferCancelled {
      record({'cancelled': true});
    }
  }
  final p = jsonDecode(await plan.readAsString()) as Json;
  connection.drop = fresh;
  record({'first': fresh, 'receipts': prefs.getKeys().length});
  check(fresh || prefs.getKeys().length == 6, 'six persisted receipts');
  Future<void> run(Future<void> Function() op) async {
    final n = connection.commits;
    try {
      await op();
    } catch (e) {
      if (!fresh || connection.commits != n + 1) rethrow;
    }
    check(connection.commits == n + 1, 'commit missing');
  }

  Future<void> send(String action, String? message, String? ref) async {
    await repo.messageAction(
      action,
      requestId: newClientRequestId(),
      dmId: scope,
      text: message,
      origin: ref,
    );
  }

  await run(() => send('message_send', 'original', null));
  final id = (await repo.historyDm(scope)).first.id;
  await run(() => send('message_send', 'reply', id));
  Future<void> upload(
    List<AttachmentSource> files,
    String title, {
    bool schedule = false,
  }) async {
    double last = 0;
    try {
      await api.uploadFiles(
        dmId: schedule ? null : scope,
        channelId: schedule ? p['feed'] as String : null,
        text: title,
        silent: schedule,
        schedule: schedule
            ? (
                id: p['schedule'] as String,
                date: DateTime.parse(p['date'] as String),
              )
            : null,
        active: () => true,
        files: files,
        onProgress: (v) {
          check(v >= last && v <= 1, 'progress');
          last = v;
        },
      );
    } finally {
      record({'upload': title, 'progress': last});
    }
  }

  await run(() => upload([sources.last], 'single'));
  if (fresh) await Future<void>.delayed(const Duration(seconds: 11));
  await run(() => upload(sources, 'album'));
  final album = (await repo.historyDm(scope))
      .firstWhere((m) => m.text == 'album');
  await run(() => send('message_forward', null, album.id));
  // Keep the burst of chunk requests below the regular per-client budget.
  if (fresh) await Future<void>.delayed(const Duration(seconds: 11));
  await run(() => upload(sources, 'schedule', schedule: true));
  check(!fresh && prefs.getKeys().isEmpty, 'confirmation cleanup');
  final rows = await repo.historyDm(scope);
  check(rows.length == 5, 'five messages');
  check(rows.expand((m) => m.attachments).length == 11, 'eleven attachments');
  for (final row in rows.where((m) => m.attachments.length == 5)) {
    for (int i = 0; i < 5; i++) {
      final item = row.attachments[i];
      check(item.filename == sources[i].name, 'order');
      final target = File('$root/${item.fileId}.saved');
      final timer = Stopwatch()..start();
      await api.downloadTo(item, target, MediaTransferCancellation());
      final us = timer.elapsedMicroseconds;
      check(
        await sha256.bind(target.openRead()).single == sources[i].digest,
        'download',
      );
      record({
        'download': item.filename,
        'bytes': await target.length(),
        'us': us,
        'sha256': sources[i].digest.toString(),
      });
    }
  }
  record({
    'messages': rows.length,
    'references': 11,
    'peakRss': ProcessInfo.maxRss,
  });
  await Future<void>.delayed(const Duration(seconds: 11));
  await secure(false);
}
