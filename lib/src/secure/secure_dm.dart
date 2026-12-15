import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart'
    show AesGcm, SecretKey, SecretBox;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:openmls/openmls.dart';
import 'package:path_provider/path_provider.dart';

import '../auth/auth_repository.dart';
import '../chat/file_api.dart'
    show MediaTransferCancellation, MediaTransferCancelled;
import '../transport/client_request_id.dart';
import 'secure_media.dart';

part 'secure_vault.dart';
part 'secure_archive.dart';
part 'secure_mls.dart';
part 'secure_actions.dart';
part 'secure_upload_journal.dart';

typedef _Map = Map<String, dynamic>;
typedef SecureRequest = Future<Map<String, dynamic>> Function(
  String type,
  Map<String, dynamic> fields,
);

const experimentalMlsBuild = bool.fromEnvironment('GRCHAT_EXPERIMENTAL_MLS');

enum SecurePhase {
  disabled,
  unsupported,
  newDevice,
  waiting,
  verify,
  inviting,
  protected,
  archive,
  localArchive,
  sealed,
  changed,
  revoked,
  unreadable,
  disconnected,
}

class SecureText {
  final bool mine;
  final String text;
  final String? id;
  final String? replyTo;
  final String? quote;
  final Map<String, dynamic>? media;
  final bool edited;
  final bool deleted;
  final bool pinned;
  final String? myReaction;
  final String? peerReaction;
  final int seq;
  String? get senderDeviceId => id?.split('/').first;
  String preview(SecureText? original) {
    if (original == null || original.id != replyTo) {
      return 'Исходное сообщение вне страницы';
    }
    if (original.deleted) return 'Сообщение удалено';
    final selected = quote;
    return selected != null && original.text.contains(selected)
        ? selected
        : original.text;
  }

  const SecureText({
    required this.mine,
    required this.text,
    this.id,
    this.replyTo,
    this.quote,
    this.media,
    this.edited = false,
    this.deleted = false,
    this.pinned = false,
    this.myReaction,
    this.peerReaction,
    this.seq = 0,
  });
  SecureText.fromRecord(Map<String, dynamic> r)
    : mine = r['mine'] as bool,
      text = r['text'] as String,
      id = r['id'] as String?,
      replyTo = r['reply'] as String?,
      quote = r['quote'] as String?,
      media = r['media'] == null
          ? null
          : jsonDecode(jsonEncode(r['media'])) as _Map,
      edited = r['edited'] == true,
      deleted = r['deleted'] == true,
      pinned = r['pinned'] == true,
      myReaction = r['my_reaction'] as String?,
      peerReaction = r['peer_reaction'] as String?,
      seq = r['seq'] as int? ?? 0;
}

const _suite = MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519;

void _require(bool ok) {
  if (!ok) throw const FormatException('MLS state mismatch');
}

String _fingerprint(String key) =>
    sha256.convert(base64Decode(key)).toString().toUpperCase();

/// Separate opt-in history. A password session is never a trust decision.
class SecureDm {
  SecureDm._(
    this.accountId,
    this.dmId,
    this._request,
    this._vault,
    this._data,
    this._exchangeEnabled,
  );

  final String accountId;
  final String dmId;
  final SecureRequest _request;
  final _Vault _vault;
  final bool _exchangeEnabled;
  _Map _data;
  _Map? _peer;
  MlsEngine? _engine;
  SecurePhase _phase = SecurePhase.disconnected;
  bool _closed = false;
  bool _failed = false;
  Future<void>? _active;
  final _signals = StreamController<_Map>.broadcast();
  final _incoming = <(int, _Map)>[];
  final _obsoletePages = <String>[];
  bool _mediaEnabled = false;
  bool _stageEnabled = false;
  bool get supportsMedia => _mediaEnabled && _phase == SecurePhase.protected;
  String? get groupId => _data['group_id'] as String?;
  Stream<Map<String, dynamic>> get callSignals => _signals.stream;
  int get unread => readable ? _data['unread'] as int? ?? 0 : 0;
  int get readThrough => _data['read_through'] as int? ?? 0;
  String? _serverDevice;
  static Future<void>? _runtime;

  SecurePhase get phase => _phase;
  bool _supportsRetirement = false;
  bool get canRevoke =>
      _supportsRetirement && _serverDevice != null && _serverDevice == deviceId;
  bool get readable =>
      _phase == SecurePhase.protected ||
      _phase == SecurePhase.archive ||
      _phase == SecurePhase.localArchive;
  int get revision => _cursor;
  bool get unconfirmedAtClose =>
      _phase == SecurePhase.archive && _data['unconfirmed'] != null;
  bool get pending => _data['out'] != null;
  String? get deviceId => _data['device_id'] as String?;
  String? get localFingerprint =>
      deviceId == null ? null : _fingerprint(_data['public_key'] as String);
  String? get peerFingerprint =>
      _peer == null ? null : _fingerprint(_peer!['public_key'] as String);
  String? get peerDevice => _peer?['device_id'] as String?;
  int get epoch => _data['epoch'] as int? ?? 0;
  Uint8List get _gid => base64Decode(_data['group_id'] as String);
  Uint8List get _signer => base64Decode(_data['signer'] as String);
  int get _cursor => _data['seq'] as int? ?? 0;
  bool get _initiator => accountId.compareTo(_peer!['user_id'] as String) < 0;
  List<SecureText> get messages => !readable
      ? const []
      : [
          for (final item
              in (_data['history'] as List? ?? const []).cast<_Map>())
            SecureText.fromRecord(item),
        ];

  static Future<SecureDm> open({
    required String serverId,
    required String accountId,
    required String dmId,
    required SecureRequest request,
    bool exchangeEnabled = experimentalMlsBuild,
    // Subscribe before the first sync advances the durable MLS cursor.
    void Function(SecureDm)? beforeSync,
    @visibleForTesting Directory? testDirectory,
  }) async {
    if (!Platform.isWindows) throw UnsupportedError('MLS');
    _require([serverId, accountId, dmId].every((v) => v.trim().isNotEmpty));
    if (exchangeEnabled) await (_runtime ??= Openmls.init());
    final vault = await _Vault.open(
      testDirectory ?? await getApplicationSupportDirectory(),
      [serverId, accountId, dmId],
    );
    try {
      final dm = SecureDm._(
        accountId,
        dmId,
        request,
        vault,
        await vault.load(),
        exchangeEnabled,
      );
      beforeSync?.call(dm);
      await dm.sync();
      if (!dm.hasStagedUpload) await dm._dropSpool();
      return dm;
    } catch (_) {
      await vault.close();
      rethrow;
    }
  }

  /// An inexpensive profile-local hint for showing the archive entry point.
  /// The existence of a lease file does not establish that messages survived.
  static Future<bool> hasLocalState({
    required String serverId,
    required String accountId,
    required String dmId,
  }) async {
    if (!Platform.isWindows) return false;
    try {
      return await _Vault.hasLocalState(
        await getApplicationSupportDirectory(),
        [serverId, accountId, dmId],
      );
    } on Exception {
      return false;
    }
  }

  Future<_Map> _call(String type, [_Map fields = const {}]) async {
    if (_closed) throw StateError('closed');
    if (!_exchangeEnabled) throw GrchatException('MLS_DISABLED');
    final response = await _request(type, {'dm_id': dmId, ...fields});
    if (_closed) throw StateError('closed');
    if (response['type'] != type) {
      throw GrchatException(response['code'] as String? ?? 'BAD_RESPONSE');
    }
    return response;
  }

  Future<void> _run(
    Future<void> Function() task, {
    bool requiresExchange = true,
  }) async {
    while (_active != null && !_closed) {
      try {
        await _active;
      } catch (_) {
        // The pending operation reports its own failure to its caller.
      }
    }
    if (_closed) throw StateError('closed');
    if (requiresExchange &&
        (!_exchangeEnabled ||
            _phase == SecurePhase.disabled ||
            _phase == SecurePhase.localArchive)) {
      throw GrchatException('MLS_DISABLED');
    }
    try {
      _active = task();
      await _active;
      if (!_closed && _phase == SecurePhase.protected) {
        for (final (at, signal) in _incoming) {
          if (at == epoch) _signals.add(signal);
        }
      }
    } on _ObsoleteAction {
      rethrow;
    } on GrchatException catch (error) {
      if (error.code == 'MLS_DISABLED') {
        _useLocalArchive();
        rethrow;
      }
      _phase = switch (error.code) {
        'UNSUPPORTED_FORMAT' ||
        'UNKNOWN_TYPE' ||
        'UNKNOWN_COMMAND' ||
        'UNSUPPORTED' ||
        'BAD_RESPONSE' => SecurePhase.unsupported,
        'DEVICE_REVOKED' => SecurePhase.revoked,
        _ => SecurePhase.disconnected,
      };
      rethrow;
    } catch (_) {
      _phase = SecurePhase.unreadable;
      rethrow;
    } finally {
      _incoming.clear();
      _active = null;
    }
  }

  Future<void> _save() async {
    try {
      await _vault.save(_data);
    } catch (_) {
      _failed = true;
      rethrow;
    }
  }

  Future<void> register() => _run(() async {
    await _sync();
    _require(_phase == SecurePhase.newDevice);
    if (deviceId == null) {
      await _prepareIdentity();
      await _save();
    }
    await _call('secure_register', {
      for (final k in ['device_id', 'public_key', 'key_package']) k: _data[k],
    });
    await _sync();
  });

  Future<void> verifyPeer(String fingerprint) => _run(() async {
    await _sync();
    _require(_phase == SecurePhase.verify && _peer != null);
    final entered = fingerprint.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    if (entered != peerFingerprint) return;
    _data['pin'] = {for (final k in _binding) k: _peer![k]};
    await _save();
    await _sync();
  });

  Future<void> revoke() => _run(() async {
    final id = deviceId;
    _require(id != null && (canRevoke || _phase == SecurePhase.revoked));
    if (canRevoke) {
      final result = await _call('secure_revoke', {'device_id': id});
      _require(result['revoked'] == true);
    }
    await _engine?.close();
    _engine = null;
    _data = {};
    _peer = null;
    _serverDevice = null;
    await _vault.erase();
    await _dropSpool();
    _failed = false;
    _phase = SecurePhase.newDevice;
    await _removeLocalFiles(id!);
    await _sync();
  });

  Future<void> sync() async {
    try {
      await _run(_sync, requiresExchange: false);
    } catch (_) {
      // Only a safe phase reaches the UI. Never log bridge or server errors.
    }
  }

  static const _binding = ['user_id', 'device_id', 'public_key'];

  void _useLocalArchive() {
    _supportsRetirement = false;
    _serverDevice = null;
    _peer = null;
    if (_failed || _data['dirty'] == true) {
      _phase = SecurePhase.unreadable;
      return;
    }
    final history = _data['history'];
    final hasHistory =
        (history is List && history.isNotEmpty) || _data['head'] is String;
    _phase = _data['device_id'] is String && _data['pin'] is _Map && hasHistory
        ? SecurePhase.localArchive
        : SecurePhase.disabled;
  }

  Future<void> _sync() async {
    if (!_exchangeEnabled) {
      _useLocalArchive();
      return;
    }
    final state = await _call('secure_status', {
      if (deviceId != null) 'device_id': deviceId,
    });
    _supportsRetirement = state['retire_v'] == 1;
    _mediaEnabled = state['secure_media_v'] == 1;
    _stageEnabled = state['secure_stage_v'] == 1;
    final sealed = _supportsRetirement && state['sealed'] == true;
    final devices = (state['devices'] as List).cast<_Map>();
    _require(devices.length <= 2);
    final own = devices.where((d) => d['user_id'] == accountId).singleOrNull;
    _serverDevice = own?['device_id'] as String?;
    _peer = devices.where((d) => d['user_id'] != accountId).singleOrNull;
    if (_failed || _data['dirty'] == true) {
      _phase = SecurePhase.unreadable;
      return;
    }
    if (state['retired_here'] == true) {
      _phase = SecurePhase.revoked;
      return;
    }
    if (own == null && sealed && _data['registered'] != true) {
      _phase = SecurePhase.sealed;
      return;
    }
    if (own == null) {
      _phase = _data['registered'] == true
          ? SecurePhase.revoked
          : SecurePhase.newDevice;
      return;
    }
    if (_serverDevice != deviceId ||
        own['public_key'] != _data['public_key'] ||
        own['key_package'] != null &&
            own['key_package'] != _data['key_package']) {
      _phase = SecurePhase.changed;
      return;
    }
    if (_data['registered'] != true) {
      _data['registered'] = true;
      await _save();
    }
    final pin = _data['pin'] as _Map?;
    // Only the pre-existing verified local binding can authenticate old frames.
    if (sealed) {
      _require(_peer == null && state['group_id'] != null);
      if (pin == null) {
        _phase = SecurePhase.sealed;
        return;
      }
      _peer = pin;
    }
    final peer = _peer;
    if (peer == null) {
      _phase = pin == null ? SecurePhase.waiting : SecurePhase.revoked;
      return;
    }
    _require(
      peer['user_id'] is String &&
          peer['device_id'] is String &&
          peer['device_id'] != deviceId &&
          peer['public_key'] != _data['public_key'] &&
          base64Decode(peer['public_key'] as String).length == 32,
    );
    if (pin == null) {
      _phase = SecurePhase.verify;
      return;
    }
    if (_binding.any((k) => pin[k] != peer[k])) {
      _phase = SecurePhase.changed;
      return;
    }
    await _ensureEngine();
    final remote = state['group_id'] as String?;
    final remoteEpoch = state['epoch'] as int;
    final local = _data['group_id'];
    _require(remote == null ? remoteEpoch == 0 : remoteEpoch >= 1);
    _require(
      local == null ||
          remote == local ||
          (remote == null && _data['out']?['kind'] == 'welcome'),
    );
    final latest = state['last_seq'] as int?;
    if (latest != null) _require(latest >= _cursor);
    if (pending && !sealed) {
      await _flush();
      return _sync();
    }
    if (remote == null) {
      _phase = SecurePhase.inviting;
      if (_initiator) {
        await _markDirty();
        await _createInvitation(peer);
        await _flush();
        await _sync();
      }
      return;
    }
    _require(remoteEpoch >= epoch);
    for (var pages = 0; pages < 128; pages++) {
      final result = await _call('secure_page', {
        'device_id': deviceId,
        'after': _cursor,
      });
      final events = (result['events'] as List).cast<_Map>();
      for (final event in events) {
        _require(
          event['group_id'] == remote &&
              event['format'] == 'mls1' &&
              (event['seq'] as int) > _cursor,
        );
        if (sealed &&
            pending &&
            event['op_id'] == _data['out']['op_id'] &&
            event['user_id'] == accountId) {
          _data['echo'] = {
            ...(_data.remove('out') as _Map),
            'seq': event['seq'],
          };
        }
        await _receive(event, peer);
      }
      if (result['has_more'] != true) {
        _require(
          epoch >= remoteEpoch &&
              _data['group_id'] == remote &&
              _data['echo'] == null,
        );
        await _checkRoster();
        if (latest != null) _require(_cursor >= latest);
        if (sealed && pending) {
          // The sealed transcript ended without an echo. Preserve the draft
          // locally, never resubmit this operation to another MLS group.
          _data['unconfirmed'] = (_data.remove('out') as _Map)['op_id'];
          await _save();
        }
        _phase = sealed ? SecurePhase.archive : SecurePhase.protected;
        return;
      }
      _require(events.isNotEmpty);
    }
    _phase = SecurePhase.disconnected;
  }

  Future<void> send(
    String text, {
    SecureText? reply,
    String? quote,
    Map<String, dynamic>? media,
    void Function()? onQueued,
  }) => _sendApp(
    text,
    reply: reply,
    onQueued: onQueued,
    extra: {'quote': ?quote, 'media': ?media},
  );

  Future<void> _sendApp(
    String text, {
    SecureText? reply,
    SecureText? target,
    void Function()? onQueued,
    required _Map extra,
  }) => _run(
    () => _publishApp(
      text,
      reply: reply,
      target: target,
      onQueued: onQueued,
      extra: extra,
    ),
  );

  Future<void> _publishApp(
    String text, {
    SecureText? reply,
    SecureText? target,
    void Function()? onQueued,
    required _Map extra,
    String? upload,
  }) async {
    _require(text.trim().isNotEmpty && utf8.encode(text).length <= 4096);
    await _sync();
    _require(_phase == SecurePhase.protected && !pending);
    final chosen = reply ?? target;
    if (chosen != null && (chosen.deleted || !await containsMessage(chosen))) {
      throw const _ObsoleteAction();
    }
    if (extra['quote'] case final String fragment) {
      if (reply == null ||
          fragment.trim().isEmpty ||
          fragment.length > 1024 ||
          !reply.text.contains(fragment)) {
        throw const _ObsoleteAction();
      }
    }
    if (extra['media'] != null && !supportsMedia) throw const _ObsoleteAction();
    final extension = jsonDecode(jsonEncode(extra)) as _Map;
    _validateExtra(extension, reply?.id);
    if (upload != null && (!_stageEnabled || !_matchesUpload(upload))) {
      throw const _ObsoleteAction();
    }
    final id = upload ?? newClientRequestId();
    final body = utf8.encode(
      jsonEncode({
        'dm_id': dmId,
        'op_id': id,
        'text': text,
        if (reply != null) 'reply': reply.id,
        if (extension.isNotEmpty) 'gr32': extension,
      }),
    );
    if (body.length > 28672) throw const _ObsoleteAction();
    await _markDirty();
    final result = await _engine!.createMessage(
      groupIdBytes: _gid,
      signerBytes: _signer,
      message: body,
    );
    if (reply != null) _data['pending_reply'] = reply.id;
    if (extension.isNotEmpty) {
      _data['pending_extra'] = extension.containsKey('call')
          ? <String, dynamic>{'call': true}
          : extension;
    }
    await _queue(id, 'app', epoch, result.ciphertext, text: text);
    try {
      await _flush();
    } finally {
      // A definitive epoch rejection has neither an outbox entry nor an echo.
      if (pending || (_data['echo'] as _Map?)?['op_id'] == id) {
        onQueued?.call();
      }
    }
    await _sync();
  }

  Future<void> rotate() => _run(() async {
    await _sync();
    _require(_phase == SecurePhase.protected && !pending);
    await _markDirty();
    final change = await _engine!.flexibleCommit(
      groupIdBytes: _gid,
      signerBytes: _signer,
      options: FlexibleCommitOptions(
        addKeyPackages: const [],
        removeIndices: Uint32List(0),
        forceSelfUpdate: true,
        consumePendingProposals: false,
        createGroupInfo: false,
        useRatchetTreeExtension: false,
        keepPending: true,
      ),
    );
    await _queue(newClientRequestId(), 'commit', epoch + 1, change.commit);
    await _flush();
    await _sync();
  });

  Future<void> _queue(
    String id,
    String kind,
    int next,
    Uint8List payload, {
    String? text,
  }) async {
    _require(!pending && payload.length <= 32768);
    _data['out'] = {
      'device_id': deviceId,
      'peer_device_id': peerDevice,
      'op_id': id,
      'kind': kind,
      'group_id': _data['group_id'],
      'epoch': next,
      'payload': base64Encode(payload),
      'format': 'mls1',
    };
    if (text != null) _data['draft'] = text;
    _data.remove('dirty');
    await _save();
  }

  Future<void> _flush() async {
    final out = _data['out'] as _Map;
    _require(
      out['peer_device_id'] == peerDevice && out['device_id'] == deviceId,
    );
    late final _Map ack;
    try {
      ack = await _sendQueued(out);
    } on GrchatException catch (error) {
      if (error.code == 'EPOCH_CONFLICT' && out['kind'] != 'welcome') {
        // The ordered relay definitively rejected this operation. Catch up
        // before any further user-initiated send, never re-encrypt silently.
        if (out['kind'] == 'commit') {
          await _engine!.clearPendingCommit(groupIdBytes: _gid);
        }
        _data.remove('out');
        _data.remove('draft');
        _data.remove('pending_reply');
        _data.remove('pending_extra');
        await _save();
      }
      rethrow;
    }
    _require((ack['seq'] as int) > _cursor);
    _data['echo'] = {...out, 'seq': ack['seq']};
    _data.remove('out');
    final completed = _staged?['id'] == out['op_id'];
    if (completed) _data.remove('staged_upload');
    await _save();
    if (completed) await _dropSpool();
  }

  Future<void> _receive(_Map event, _Map peer) async {
    String? text, replyTo;
    _Map? extra;
    final mine = event['user_id'] == accountId;
    if (mine) {
      final echo = _data['echo'] as _Map;
      _require(
        echo.entries.every(
          (e) => e.key == 'peer_device_id' || e.value == event[e.key],
        ),
      );
      // Earlier peer messages in the old epoch may precede our own echo.
      if (echo['kind'] == 'commit') {
        await _markDirty();
        await _engine!.mergePendingCommit(groupIdBytes: _gid);
        _data['epoch'] = echo['epoch'];
        await _checkRoster();
      }
      _data.remove('echo');
      text = _data.remove('draft') as String?;
      replyTo = _data.remove('pending_reply') as String?;
      extra = _data.remove('pending_extra') as _Map?;
    } else {
      _require(
        event['user_id'] == peer['user_id'] &&
            event['device_id'] == peer['device_id'],
      );
      final body = await _process(event);
      text = body?.text;
      replyTo = body?.replyTo;
      extra = body?.extra;
    }
    if (extra?['call'] != null) {
      if (!mine && _incoming.length < 32) {
        _incoming.add((epoch, extra!['call'] as _Map));
      }
    } else if (extra?['action'] != null) {
      await _applyAction(extra!, mine);
    } else if (text != null) {
      final history = (_data['history'] ??= <dynamic>[]) as List;
      history.add(<String, dynamic>{
        'mine': mine,
        'text': text,
        'id': "${event['device_id']}/${event['op_id']}",
        'reply': ?replyTo,
        'seq': event['seq'],
        'quote': ?extra?['quote'],
        'media': ?extra?['media'],
      });
      if (!mine) _data['unread'] = (_data['unread'] as int? ?? 0) + 1;
      await _spill(history);
    }
    _data['seq'] = event['seq'];
    _data.remove('dirty');
    await _save();
    for (final id in _obsoletePages) {
      try {
        await _pageFile(id).delete();
      } on FileSystemException {
        // A stale encrypted page will be picked up on local revocation.
      }
    }
    _obsoletePages.clear();
  }

  Future<void> close() async {
    _closed = true;
    try {
      await _active;
    } catch (_) {
      // The cancelled request must not outlive the account.
    }
    try {
      await _engine?.close();
    } finally {
      unawaited(_signals.close());
      _data = {};
      _peer = null;
      _phase = SecurePhase.disconnected;
      await _vault.close();
    }
  }
}
