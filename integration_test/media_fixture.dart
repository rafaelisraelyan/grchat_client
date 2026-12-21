import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/pending_operations.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

Future<ProviderContainer> openMediaFixtureAccount(
  Map<String, dynamic> fixture,
  int port,
  String nick,
) async {
  final container = ProviderContainer(
    overrides: [
      pendingOperationsProvider.overrideWith((ref) {
        final root = Directory.systemTemp.createTemp('grchat_fixture_pending_');
        ref.onDispose(
          () => unawaited(root.then((d) => d.delete(recursive: true))),
        );
        return PendingOperations.profile(() => root);
      }),
      mediaDiskCacheProvider.overrideWith((ref) {
        Directory? cacheRoot;
        ref.onDispose(() {
          if (cacheRoot case final root?) {
            unawaited(root.delete(recursive: true));
          }
        });
        return MediaDiskCache(
          root: () async => cacheRoot ??= await Directory.systemTemp.createTemp(
            'grchat_fixture_media_',
          ),
        );
      }),
      connectionProvider.overrideWith((ref) {
        final connection = GrchatConnection(devCaPath: fixture['ca'] as String);
        ref.onDispose(connection.dispose);
        return connection;
      }),
    ],
  );
  try {
    await container.read(connectionProvider).connect('127.0.0.1', port);
    final auth = container.read(authRepositoryProvider);
    final random = Random.secure();
    final password = base64UrlEncode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final email = '$nick@feature-fixture.invalid';
    await auth.register(nick: nick, email: email, password: password);
    final mail = File(fixture['mail'] as String);
    for (var attempt = 0; attempt < 100; attempt++) {
      if (await mail.exists()) {
        final lines = await mail.readAsLines();
        final prefix = '$email\t';
        final matching = lines.where((line) => line.startsWith(prefix));
        if (matching.isNotEmpty) {
          await auth.verifyEmail(
            email: email,
            code: matching.last.substring(prefix.length).trim(),
          );
          container
              .read(sessionProvider.notifier)
              .set(await auth.login(login: nick, password: password));
          return container;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    throw StateError('Test inbox did not deliver the registration code');
  } catch (_) {
    container.dispose();
    rethrow;
  }
}
