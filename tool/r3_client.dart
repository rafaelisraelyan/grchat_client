import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

import 'package:grchat_client/main.dart' show GrchatApp;
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/desktop/desktop_log.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

class _MediaTrust extends HttpOverrides {
  _MediaTrust(this.context);
  final SecurityContext context;

  @override
  HttpClient createHttpClient(SecurityContext? _) =>
      super.createHttpClient(context);
}

Future<String> _mailCode(File mailbox, String email) async {
  final prefix = '$email\t';
  for (var i = 0; i < 100; i++) {
    final lines = await mailbox.readAsLines();
    final codes = lines.where((line) => line.startsWith(prefix));
    if (codes.isNotEmpty) return codes.last.substring(prefix.length).trim();
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  throw StateError('Fixture verification timed out');
}

Future<void> main(List<String> args) async {
  if (!kDebugMode || !Platform.isWindows || args.length != 2) {
    throw StateError('Use the isolated Windows R3 launcher');
  }
  final root = Directory(args[0]);
  final role = args[1];
  if (role != 'A' && role != 'B') throw ArgumentError('Unknown fixture role');
  final config = jsonDecode(
    File('${root.path}/ready.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final port = (config['ports'] as Map<String, dynamic>)[role] as int;
  final nick = role == 'A' ? 'r3_alfa' : 'r3_beta';
  final email = '$nick@r3-fixture.invalid';
  DesktopLog.debugPath = '${root.path}/client-$role.log';
  WidgetsFlutterBinding.ensureInitialized();
  // The fixture must never open the desktop user profile.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({
    'server_host': '127.0.0.1',
    'server_port': port,
  });
  final trust = SecurityContext(withTrustedRoots: true)
    ..setTrustedCertificates(config['mediaCa'] as String);
  HttpOverrides.global = _MediaTrust(trust);
  await windowManager.ensureInitialized();
  const title = String.fromEnvironment(
    'GRCHAT_R3_WINDOW_TITLE',
    defaultValue: 'GRChat R3',
  );
  await windowManager.setTitle('$title $role · $nick');

  final container = ProviderContainer(
    overrides: [
      mediaDiskCacheProvider.overrideWithValue(
        MediaDiskCache(
          root: () async => Directory.fromUri(root.uri.resolve('cache-$role/')),
        ),
      ),
      connectionProvider.overrideWith((ref) {
        final connection = GrchatConnection(devCaPath: config['ca'] as String);
        ref.onDispose(connection.dispose);
        return connection;
      }),
    ],
  );
  try {
    final connection = container.read(connectionProvider);
    await connection.connect('127.0.0.1', port);
    final auth = container.read(authRepositoryProvider);
    final secureRandom = Random.secure();
    final password = base64UrlEncode(
      List.generate(24, (_) => secureRandom.nextInt(256)),
    );
    await auth.register(nick: nick, email: email, password: password);
    await auth.verifyEmail(
      email: email,
      code: await _mailCode(File(config['mail'] as String), email),
    );
    final session = await auth.login(login: nick, password: password);
    container.read(sessionProvider.notifier).set(session);
    final dmReady = File('${root.path}/conversation-ready');
    if (role == 'A') {
      for (var i = 0; i < 160; i++) {
        final reply = await connection.request(
          'dm_open',
          fields: {'session_token': session.token, 'nick': 'r3_beta'},
        );
        if (reply['type'] == 'dm_opened') {
          await dmReady.writeAsString('ready');
          break;
        }
        if (reply['code'] != 'NOT_FOUND') {
          throw StateError('Could not open fixture conversation');
        }
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } else {
      for (var i = 0; i < 160 && !await dmReady.exists(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
    if (!await dmReady.exists()) throw StateError('Fixture peer unavailable');
    DesktopLog.write(
      'R3 ready role=$role nick=$nick pid=$pid generation=${connection.socketGeneration}',
    );
    await File('${root.path}/client-$role.ready').writeAsString('$pid');
    runApp(
      UncontrolledProviderScope(
        container: container,
        child: const GrchatApp(enableDesktopIntegrations: false),
      ),
    );
  } catch (error) {
    DesktopLog.write('R3 bootstrap failed: ${error.runtimeType}');
    container.dispose();
    exitCode = 1;
    exit(1);
  }
}
