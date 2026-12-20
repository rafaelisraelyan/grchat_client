// Separate process per order. Requires both checked test artifacts.
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/native_core/generated/api.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/native_core/research_library.dart';
import 'package:openmls/openmls.dart';

import '../../test/native_core/locked_library.dart';

/// Port zero is rejected by Endpoint::new before any socket is opened.
/// The typed failure still has to make an asynchronous round trip over FRB.
Future<void> _verifyAsyncReply() async {
  try {
    await openTransport(
      host: '127.0.0.1',
      port: 0,
      publicKey: '',
      requireSigned: true,
      maxQueued: 1,
    ).timeout(const Duration(seconds: 4));
  } on TransportFault catch (failure) {
    if (failure == TransportFault.invalid) return;
    rethrow;
  }
  throw StateError('Core accepted an invalid endpoint');
}

Future<void> _coreWorker() async {
  await ensureCoreLibrary();
  await _verifyAsyncReply();
}

void main() {
  const first = bool.fromEnvironment('GRCHAT_RESEARCH_FIRST');
  test(
    'exclusive handle rejects both DLLs until unlocked',
    checkLockedLibraries,
  );

  test(first ? 'Research requested first' : 'Core requested first', () async {
    expect(nativeCoreEnabled, isTrue);
    expect(Openmls.isInitialized, isFalse);
    Future<void> research() async {
      final initializing = ensureResearchLibrary();
      expect(identical(initializing, ensureResearchLibrary()), isTrue);
      await initializing;
      Openmls.ensureInitialized();
    }

    if (first) await research();
    await ensureCoreLibrary();
    final previous = operationId();
    expect(previous, isNotEmpty);
    if (!first) {
      expect(Openmls.isInitialized, isFalse);
      await research();
    }
    const suite = MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519;
    expect(MlsGroupConfig.defaultConfig(ciphersuite: suite).ciphersuite, suite);
    await _verifyAsyncReply();
    for (var cycle = 0; cycle < 8; cycle++) {
      await Isolate.run(_coreWorker).timeout(const Duration(seconds: 8));
      // Allow native shutdown finalizers to run before probing the main isolate.
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(operationId(), isNot(previous));
      await _verifyAsyncReply();
      expect(
        MlsGroupConfig.defaultConfig(ciphersuite: suite).ciphersuite,
        suite,
      );
    }
  });
}
