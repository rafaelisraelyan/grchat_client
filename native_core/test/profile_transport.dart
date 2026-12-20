// Windows Profile benchmark only. No app entrypoint imports this library.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/file_api.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/generated/frb_generated.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:grchat_client/src/transport/server_sign.dart';

import 'windows_metrics.dart';

const _loopback = '127.0.0.1';
const _size = 1048771;
const _window = 4 * 24576;

/// Counts encrypted bytes without terminating TLS. The disconnect test is
/// performed through the same local proxy in both implementations.
class TrafficProxy {
  TrafficProxy(this.server, this.upstream) {
    server.listen(_accept);
  }
  final ServerSocket server;
  final int upstream;
  Socket? _down;
  Socket? _up;
  int read = 0;
  int written = 0;
  int connections = 0;

  Future<void> _accept(Socket down) async {
    connections++;
    _down = down;
    final up = await Socket.connect(_loopback, upstream);
    if (_down != down) {
      up.destroy();
      down.destroy();
      return;
    }
    _up = up;
    for (final socket in [up, down]) {
      socket.setOption(SocketOption.tcpNoDelay, true);
    }
    down.listen(
      (bytes) {
        written += bytes.length;
        up.add(bytes);
      },
      onDone: up.destroy,
      onError: (_) => up.destroy(),
    );
    up.listen(
      (bytes) {
        read += bytes.length;
        down.add(bytes);
      },
      onDone: down.destroy,
      onError: (_) => down.destroy(),
    );
  }

  void cut() {
    _down?.destroy();
    _up?.destroy();
    _down = null;
    _up = null;
  }

  Future<void> close() async {
    cut();
    await server.close();
  }
}

void _check(bool ok, String phase) {
  if (!ok) throw StateError(phase);
}

Future<Session> _login(GrchatConnection client, String nick, File mail) async {
  final repository = AuthRepository(client);
  final address = '$nick@example.test';
  final password = 'Synthetic!$nick';
  _check(
    await repository.register(nick: nick, email: address, password: password),
    'registration',
  );
  final matcher = RegExp(RegExp.escape(address) + r'\t(\d{6})');
  for (var i = 0; i < 80; i++) {
    final text = await mail.exists() ? await mail.readAsString() : '';
    final code = matcher.firstMatch(text)?.group(1);
    if (code != null) {
      await repository.verifyEmail(email: address, code: code);
      return repository.login(login: nick, password: password);
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('fixture mailbox');
}

Future<Map<String, dynamic>> _request(
  GrchatConnection client,
  Session account,
  String type, [
  Map<String, dynamic> fields = const {},
]) async {
  final reply = await client.request(
    type,
    fields: {...fields, 'session_token': account.token},
  );
  _check(reply['type'] != 'error' && reply['sig'] is String, type);
  return reply;
}

class TransportProfile {
  TransportProfile._(this.client, this.peer, this.proxy, this.source, this.dir);

  final GrchatConnection client;
  final GrchatConnection peer;
  final TrafficProxy proxy;
  final String source;
  final Directory dir;
  late final Session account;
  late final Session sender;
  late final String dm;
  late final FileApi api;
  late final Attachment attachment;
  late final Digest expected;
  late final int recoveryUs;

  static Future<TransportProfile> open(
    String mode,
    Directory fixture,
    Directory dir,
  ) async {
    _check(kProfileMode && Platform.isWindows && fixture.isAbsolute, 'profile');
    final descriptor = jsonDecode(
      await File.fromUri(fixture.uri.resolve('ready.json')).readAsString(),
    ) as Map<String, dynamic>;
    final port = descriptor['serverPort'] as int;
    final signer = descriptor['signer'] as String;
    final revision = descriptor['serverSha'] as String;
    _check(
      port >= 1024 &&
          port <= 65535 &&
          RegExp(r'^[0-9a-f]{64}$').hasMatch(signer) &&
          RegExp(r'^[0-9a-f]{40}$').hasMatch(revision),
      'fixture',
    );
    final ca = await File.fromUri(fixture.uri.resolve('peer.pem'))
        .readAsBytes();
    final trust = SecurityContext()..setTrustedCertificatesBytes(ca);
    GrchatConnection reference() => GrchatConnection(
      connector: (host, p) {
        _check(host == _loopback, 'host');
        return SecureSocket.connect(host, p, context: trust);
      },
      verifier: (line) async =>
          await checkServerSig(line, signer) == ServerSigCheck.ok
          ? ServerSigCheck.ok
          : ServerSigCheck.bad,
    );
    final GrchatConnection client;
    if (mode == 'rust') {
      final path = File(Platform.resolvedExecutable).parent.uri
          .resolve('grchat_bridge.dll')
          .toFilePath();
      await GrchatNative.init(externalLibrary: ExternalLibrary.open(path));
      // The profile runner has its own loopback-only connection factory.
      // No dev CA or path override is enabled in the normal profile app.
      // ignore: invalid_use_of_visible_for_testing_member
      client = NativeGrchatConnection.testing((host, p, limit) {
        _check(host == _loopback, 'host');
        return openTransport(
          host: host,
          port: p,
          publicKey: signer,
          requireSigned: true,
          fixtureCaPem: ca,
          maxQueued: limit,
        );
      });
    } else {
      _check(mode == 'dart', 'mode');
      client = reference();
    }
    final proxy = TrafficProxy(await ServerSocket.bind(_loopback, 0), port);
    final run = TransportProfile._(client, reference(), proxy, revision, dir);
    try {
      await run._prepare(File.fromUri(fixture.uri.resolve('mail.tsv')));
      return run;
    } catch (_) {
      await run.close();
      rethrow;
    }
  }

  Future<void> _prepare(File mail) async {
    await Future.wait([
      client.connect(_loopback, proxy.server.port),
      peer.connect(_loopback, proxy.upstream),
    ]);
    final tag = Random.secure()
        .nextInt(1 << 30)
        .toRadixString(16)
        .padLeft(8, '0');
    account = await _login(client, 'p$tag', mail);
    sender = await _login(peer, 'q$tag', mail);
    dm =
        (await _request(client, account, 'dm_open', {
              'nick': sender.nick,
            }))['dm_id']
            as String;
    api = FileApi(client, account, transfers: () => true);
    final content = Uint8List(_size);
    for (var i = 0; i < content.length; i++) {
      content[i] = i % 251;
    }
    expected = sha256.convert(content);
    await api.upload(
      channelId: null,
      dmId: dm,
      filename: 'profile.txt',
      bytes: content,
      mime: 'text/plain',
    );
    final index = await _request(client, account, 'history', {
      'dm_id': dm,
      'limit': 1,
    });
    attachment = Attachment.fromJson(
      index['messages'][0]['attachments'][0] as Map<String, dynamic>,
    );
    final target = File.fromUri(dir.uri.resolve('warmup'));
    await api.downloadTo(attachment, target, MediaTransferCancellation());
    _check(
      await sha256.bind(target.openRead()).single == expected,
      'warmup hash',
    );

    final oldGeneration = client.socketGeneration;
    final resumed = client.status.firstWhere((s) => s == ConnStatus.connected);
    final timer = Stopwatch()..start();
    proxy.cut();
    await resumed.timeout(const Duration(seconds: 10));
    final auth = AuthRepository(client)..session = account;
    _check(await auth.ensureSession(), 'resume session');
    recoveryUs = timer.elapsedMicroseconds;
    _check(
      client.socketGeneration > oldGeneration && proxy.connections == 2,
      'single recovery',
    );
  }

  Future<Map<String, Object>> traffic() async {
    final startUp = proxy.written;
    final startDown = proxy.read;
    final pings = <int>[];
    final pushes = <int>[];
    final pages = <int>[];
    final downloads = <int>[];
    final complete = <File>[];
    var progressCount = 0;
    for (var n = 0; n < 2; n++) {
      for (var i = 0; i < 5; i++) {
        final t = Stopwatch()..start();
        final result = await client.request('ping', reqId: 'ping-$n-$i');
        pings.add(t.elapsedMicroseconds);
        _check(
          result['type'] == 'pong' && result['req_id'] == 'ping-$n-$i',
          'correlated ping',
        );
      }
      final push = client.pushes.firstWhere(
        (event) => event['type'] == 'message_new' && event['dm_id'] == dm,
      );
      final pushTimer = Stopwatch()..start();
      final response = await _request(peer, sender, 'message_send', {
        'dm_id': dm,
        'text': 'fixture $n',
      });
      final received = await push.timeout(const Duration(seconds: 5));
      pushes.add(pushTimer.elapsedMicroseconds);
      _check(response['message_id'] == received['message_id'], 'matched push');
      final pageTimer = Stopwatch()..start();
      final page = await _request(client, account, 'history', {
        'dm_id': dm,
        'limit': 50,
      });
      pages.add(pageTimer.elapsedMicroseconds);
      _check((page['messages'] as List).length == n + 2, 'history');
      final target = File.fromUri(dir.uri.resolve('complete-$n'));
      final download = Stopwatch()..start();
      await api.downloadTo(
        attachment,
        target,
        MediaTransferCancellation(),
        onProgress: (_) => progressCount++,
      );
      downloads.add(download.elapsedMicroseconds);
      complete.add(target);
    }
    await _request(client, account, 'dm_list');
    final cancelled = File.fromUri(dir.uri.resolve('cancelled'));
    final cancel = MediaTransferCancellation();
    var prefix = 0;
    try {
      await api.downloadTo(
        attachment,
        cancelled,
        cancel,
        onProgress: (progress) {
          prefix = (progress * _size).round();
          if (prefix >= 4 * _window) cancel.cancel();
        },
      );
      throw StateError('cancel ignored');
    } on MediaTransferCancelled {
      _check(prefix == 4 * _window, 'cancellation boundary');
    }
    final downBytes = proxy.read - startDown;
    final upBytes = proxy.written - startUp;
    _check(proxy.connections == 2, 'unexpected reconnect');
    _complete = complete;
    return {
      'server': source,
      'ping_us': pings,
      'push_us': pushes,
      'page_us': pages,
      'download_us': downloads,
      'download_bytes': _size * downloads.length,
      'download_callbacks': progressCount,
      'cancel_after_bytes': prefix,
      'tls_client_rx_bytes': downBytes,
      'tls_client_tx_bytes': upBytes,
      'recovery_us': recoveryUs,
      'connections': proxy.connections,
      // Excludes setup, resume and the sender's two message_send calls.
      'planned_client_requests': {
        'ping': pings.length,
        'dm_list': 1,
        'history': pages.length,
        'file_get': complete.length + 1,
        'file_cancel': 1,
        'file_read': complete.length * ((_size + _window - 1) ~/ _window) + 4,
      },
      'errors': 0,
    };
  }

  late List<File> _complete;
  Future<Map<String, Object>> validateAndMeasureCalls() async {
    for (final file in _complete) {
      _check(
        await sha256.bind(file.openRead()).single == expected,
        'download hash',
      );
    }
    final times = <int>[];
    const iterations = 10000;
    for (var pass = 0; pass <= 15; pass++) {
      final t = Stopwatch()..start();
      var sum = 0;
      for (var i = 0; i < iterations; i++) {
        sum += client.socketGeneration;
      }
      final elapsed = t.elapsedMicroseconds;
      _check(sum == iterations * client.socketGeneration, 'socket changed');
      if (pass > 0) times.add(elapsed);
    }
    return {
      'socket_generation_calls': iterations,
      'socket_generation_batch_us': distribution(times),
      'verified_files': _complete.length,
    };
  }

  Future<void> close() async {
    await Future.wait([client.dispose(), peer.dispose()]);
    await proxy.close();
  }
}
