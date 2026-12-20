import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:openmls/openmls.dart';
import 'package:path_provider/path_provider.dart';

import '../native_core/research_library.dart';
import '../transport/client_request_id.dart';
import 'device_directory.dart';

typedef _Map = Map<String, dynamic>;

/// Research-only account directory. It shares the Windows vault lock, never
/// reads or mutates any prior DM or SQLCipher record, and exports public data only.
final class DeviceDirectoryStore {
  DeviceDirectoryStore._(this.serverId, this.accountId, this._root, this._key);

  final String serverId, accountId, _key;
  final Directory _root;
  late final String localDeviceId;
  late final List<int> localMlsPublicKey;
  static const _vault = FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );
  static const _suite = MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519;

  static Future<DeviceDirectoryStore> open({
    required String serverId,
    required String accountId,
    @visibleForTesting Directory? testDirectory,
  }) async {
    if (!Platform.isWindows || serverId.isEmpty || accountId.isEmpty) {
      throw UnsupportedError('Windows device vault required');
    }
    await ensureResearchLibrary();
    final app = testDirectory ?? await getApplicationSupportDirectory();
    final root = await Directory('${app.path}/mls1').create(recursive: true);
    final scope = sha256.convert(
      utf8.encode(jsonEncode([root.absolute.path, serverId, accountId])),
    );
    final store = DeviceDirectoryStore._(
      serverId,
      accountId,
      root,
      'devices_v1_$scope',
    );
    await store._lock(() async {
      final stored = await _vault.read(key: store._key);
      if (stored == null) await store._create();
      final row = await store._read();
      store.localDeviceId = row['id'] as String;
      store.localMlsPublicKey = List.unmodifiable(
        base64Decode(row['public'] as String),
      );
    });
    return store;
  }

  Future<T> _lock<T>(Future<T> Function() task) async {
    final lease = await File('${_root.path}/vault.lock')
        .open(mode: FileMode.append);
    try {
      await lease.lock(FileLock.blockingExclusive);
      return await task();
    } finally {
      await lease.close();
    }
  }

  Future<void> _create() async {
    final control = await Ed25519().newKeyPair();
    final mls = MlsSignatureKeyPair.generate(ciphersuite: _suite);
    final secret = mls.privateKey();
    final public = mls.publicKey();
    Uint8List? signer;
    try {
      signer = serializeSigner(
        ciphersuite: _suite,
        privateKey: secret,
        publicKey: public,
      );
      await _save({
        'id': newClientRequestId(),
        'public': base64Encode(public),
        'signer': base64Encode(signer),
        'control': base64Encode(await control.extractPrivateKeyBytes()),
      });
    } finally {
      secret.fillRange(0, secret.length, 0);
      signer?.fillRange(0, signer.length, 0);
      mls.dispose();
      control.destroy();
    }
  }

  Future<_Map> _read() async {
    final raw = await _vault.read(key: _key);
    if (raw == null) throw StateError('Device vault unavailable');
    return jsonDecode(raw) as _Map;
  }

  Future<void> _save(_Map row) async {
    final value = jsonEncode(row);
    await _vault.write(key: _key, value: value);
    if (await _vault.read(key: _key) != value) {
      throw StateError('Vault write failed');
    }
  }

  Future<DeviceDirectory?> _restore(_Map row) async {
    if (row['id'] != localDeviceId ||
        row['public'] != base64Encode(localMlsPublicKey)) {
      throw StateError('Local device changed');
    }
    if (!row.containsKey('directory')) return null;
    final value = await DeviceDirectory.bootstrap(
      row['directory'] as String,
      checkedFingerprint: row['pin'] as String,
      checkedHead: row['head'] as String,
    );
    await _checkLocal(row, value);
    return value;
  }

  Future<void> _checkLocal(_Map row, DeviceDirectory value) async {
    if (value.accountId != accountId || value.serverId != serverId) {
      throw StateError('Wrong device scope');
    }
    // Before approval our ID is absent. Once present it must describe this
    // exact installation, including the independent control key.
    final entry = value.active[localDeviceId];
    if (entry == null) return;
    final key = await _control(row, (pair) => pair.extractPublicKey());
    if (entry.mlsKey != row['public'] ||
        entry.controlKey != base64Encode(key.bytes)) {
      throw StateError('Local device identity changed');
    }
  }

  Future<DeviceDirectory?> load() => _lock(() async => _restore(await _read()));

  Future<T> _control<T>(_Map row, Future<T> Function(SimpleKeyPair) use) async {
    final seed = base64Decode(row['control'] as String);
    SimpleKeyPair? signer;
    try {
      signer = await Ed25519().newKeyPairFromSeed(seed);
      return await use(signer);
    } finally {
      seed.fillRange(0, seed.length, 0);
      signer?.destroy();
    }
  }

  /// A local proof is never an approval. A user must compare its fingerprint
  /// out of band and explicitly endorse the displayed request on the primary.
  Future<DeviceEnrollment> request() => _lock(() async {
    final row = await _read();
    final current = await _restore(row);
    if (current?.active.containsKey(localDeviceId) == true ||
        current?.retired(localDeviceId) == true) {
      throw StateError('Already approved');
    }
    return _control(
      row,
      (control) => DeviceEnrollment.create(
        serverId: serverId,
        accountId: accountId,
        deviceId: localDeviceId,
        signatureKey: localMlsPublicKey,
        control: control,
        current: current,
      ),
    );
  });

  Future<DeviceDirectory> _change(
    String? expectedHead,
    Future<DeviceDirectory> Function(_Map row, DeviceDirectory? current) update,
  ) => _lock(() async {
    final row = await _read();
    final current = await _restore(row);
    if (current?.head != expectedHead) throw StateError('Directory changed');
    final next = await update(row, current);
    if (identical(current, next)) return next;
    await _checkLocal(row, next);
    await _save({
      ...row,
      'pin': next.primary.fingerprint,
      'head': next.head,
      'directory': next.encoded,
    });
    return next;
  });

  Future<DeviceDirectory> makePrimary(DeviceEnrollment local) =>
      _change(null, (row, _) async {
        if (local.deviceId != localDeviceId || local.mlsKey != row['public']) {
          throw StateError('Device changed');
        }
        return DeviceDirectory.establish(
          local,
          checkedFingerprint: local.fingerprint,
        );
      });

  Future<DeviceDirectory> importDirectory(
    String wire, {
    required String? expectedHead,
    required String checkedFingerprint,
    required String checkedHead,
  }) => _change(expectedHead, (_, prior) async {
    final incoming = await DeviceDirectory.bootstrap(
      wire,
      checkedFingerprint: checkedFingerprint,
      checkedHead: checkedHead,
    );
    if (prior != null) return prior.advance(wire);
    return incoming;
  });

  Future<DeviceDirectory> approve(
    String wire, {
    required String expectedHead,
    required String checkedFingerprint,
  }) => _change(expectedHead, (row, prior) async {
    final candidate = await DeviceEnrollment.parse(wire);
    return _control(
      row,
      (key) => prior!.approve(
        candidate,
        checkedFingerprint: checkedFingerprint,
        signer: key,
      ),
    );
  });

  Future<DeviceDirectory> revoke(
    DeviceEnrollment selected, {
    required String expectedHead,
  }) => _change(
    expectedHead,
    (row, prior) =>
        _control(row, (key) => prior!.revoke(selected, signer: key)),
  );

  /// Require the last expected directory head and the exact local MLS key.
  /// The callback also has to verify actual membership and epoch via OpenMLS.
  Future<T> withLocalMlsSigner<T>(
    String expectedHead,
    Future<T> Function(Uint8List) use,
  ) async {
    final bytes = await _lock(() async {
      final row = await _read();
      final dir = await _restore(row);
      if (dir == null ||
          dir.head != expectedHead ||
          !dir.trusts(
            accountId: accountId,
            deviceId: localDeviceId,
            signatureKey: localMlsPublicKey,
          )) {
        throw StateError('Inactive device');
      }
      return base64Decode(row['signer'] as String);
    });
    try {
      final result = await use(bytes);
      if ((await load())?.head != expectedHead) {
        throw StateError('Directory changed');
      }
      return result;
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }
}
