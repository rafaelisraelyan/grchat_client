import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:openmls/openmls.dart';

import '../transport/client_request_id.dart';
import 'device_directory.dart';
import 'device_directory_store.dart';
import 'secure_dm.dart' show SecureRequest, experimentalMlsBuild;

const _suite = MlsCiphersuite.mls128DhkemX25519Aes128GcmSha256Ed25519;
typedef GroupEnvelope = Map<String, dynamic>;
typedef GroupLeaf = ({String account, String device});

void _check(bool ok) {
  if (!ok) throw const FormatException('Unverified group transition');
}

MlsCapabilities _capabilities() => MlsCapabilities(
  versions: Uint16List.fromList([1]),
  ciphersuites: Uint16List.fromList([1]),
  extensions: Uint16List(0),
  proposals: Uint16List(0),
  credentials: Uint16List.fromList([1]),
);

MlsGroupConfig _config() {
  final config = MlsGroupConfig.defaultConfig(ciphersuite: _suite);
  _check(
    config.maxPastEpochs == 0 &&
        config.wireFormatPolicy == MlsWireFormatPolicy.ciphertext,
  );
  return config;
}

/// A locally approved, immutable set of group participants. The application
/// must obtain each root and current directory head independently of the relay.
final class GroupRoster {
  GroupRoster(Iterable<DeviceDirectory> verified)
    : directories = Map.unmodifiable({
        for (final d in verified) d.accountId: d,
      }) {
    _check(
      directories.isNotEmpty &&
          directories.length == verified.length &&
          directories.values.map((d) => d.serverId).toSet().length == 1,
    );
    _check(
      leaves.isNotEmpty &&
          leaves.length <= 32 &&
          leaves.map((l) => key(l)).toSet().length == leaves.length,
    );
  }

  final Map<String, DeviceDirectory> directories;
  late final Set<GroupLeaf> leaves = Set.unmodifiable({
    for (final d in directories.values)
      for (final device in d.active.keys)
        (account: d.accountId, device: device),
  });
  String key(GroupLeaf leaf) =>
      directories[leaf.account]!.active[leaf.device]!.mlsKey;
  bool trusts(GroupLeaf leaf, List<int> key) =>
      directories[leaf.account]?.trusts(
        accountId: leaf.account,
        deviceId: leaf.device,
        signatureKey: key,
      ) ==
      true;
  String? head(String account) => directories[account]?.head;
  bool same(GroupRoster other) =>
      directories.length == other.directories.length &&
      directories.keys.every((k) => head(k) == other.head(k));
}

/// One instance per leased, encrypted OpenMLS DB and group. [approved] must
/// return the latest local approval, never data supplied by secure_group_page.
/// A changed roster suspends text and exports until a matching MLS commit.
/// The caller serializes the underlying engine and persists the approved
/// roster, group ID and cursor separately from the legacy 1:1 vault.
final class GroupChannel {
  GroupChannel({
    required this.engine,
    required this.store,
    required this.dmId,
    required this.owner,
    required this.approved,
    required this.request,
    this.ephemeral = false,
  }) {
    if (!experimentalMlsBuild) throw UnsupportedError('Research only');
    _check(dmId.isNotEmpty && owner.isNotEmpty);
  }
  final MlsEngine engine;
  final DeviceDirectoryStore store;
  final String dmId, owner;
  final GroupRoster Function() approved;
  final SecureRequest request;
  // The manual history excerpt uses a disposable, offline MLS database.
  final bool ephemeral;
  static const _vault = FlutterSecureStorage(
    wOptions: WindowsOptions(useBackwardCompatibility: false),
  );
  String get _journalKey =>
      'group_change_v1_${sha256.convert(utf8.encode(jsonEncode([store.serverId, dmId, owner, local.account, local.device])))}';

  Map<String, String> _heads(GroupRoster roster) => {
    for (final entry in roster.directories.entries) entry.key: entry.value.head,
  };

  Future<void> _recordChange(
    GroupRoster target,
    GroupEnvelope out, {
    int? accepted,
  }) async {
    final value = jsonEncode({
      'operation': out,
      'through': cursor,
      'accepted': ?accepted,
      'fingerprint': await _fingerprint(_id!),
      'previous': _current == null ? null : _heads(_current!),
      'target': _heads(target),
    });
    await _vault.write(key: _journalKey, value: value);
    _check(await _vault.read(key: _journalKey) == value);
  }

  /// Under the same exclusive engine lease used for change(), reattach the
  /// original ciphertext before retrying or reading its echo. Neither the old
  /// roster nor the approved target may be reconstructed from relay data.
  /// A new group has no previous roster. Never clear a record on a mismatch.
  Future<void> restoreChange({GroupRoster? previous}) => _run(() async {
    _check(!ephemeral && local.account == owner && _id == null && !pending);
    final raw = await _vault.read(key: _journalKey);
    if (raw == null) throw StateError('No saved group change');
    final record = jsonDecode(raw) as GroupEnvelope;
    final out = record['operation'] as GroupEnvelope;
    final id = base64Decode(out['group_id'] as String);
    final from = (out['epoch'] as int) - 1;
    final through = record['through'] as int;
    final target = await _verified();
    bool matches(Object? stored, GroupRoster roster) =>
        stored is Map &&
        stored.length == roster.directories.length &&
        roster.directories.entries.every((e) => stored[e.key] == e.value.head);
    _check(
      out['kind'] == 'commit' &&
          out['dm_id'] == dmId &&
          out['device_id'] == local.device &&
          base64Encode(id) == out['group_id'] &&
          id.isNotEmpty &&
          id.length <= 64 &&
          matches(record['target'], target) &&
          (from == 0
              ? through == 0 && previous == null && record['previous'] == null
              : from > 0 &&
                    through > 0 &&
                    previous != null &&
                    matches(record['previous'], previous)),
    );
    if (previous != null) {
      for (final old in previous.directories.values) {
        final next = target.directories[old.accountId];
        if (next != null && old.head != next.head) {
          await old.advance(next.encoded);
        }
      }
    }
    if (await engine.groupEpoch(groupIdBytes: id) == BigInt.from(from + 1)) {
      // The native transaction committed but the journal survived. Never
      // resubmit or merge again. Require the exact ordered echo, including
      // the Welcome, before exposing the new roster or its media keys.
      await _tree(id, from + 1, target);
      final rows = await _page(base64Encode(id), through);
      _check(rows.isNotEmpty);
      final echo = Map<String, dynamic>.of(rows.first);
      _check(
        echo['user_id'] == local.account &&
            _exactEcho(out, echo) &&
            (record['accepted'] == null || record['accepted'] == echo['seq']),
      );
      await _tree(id, from + 1, target);
      _check(
        (await _verified()).same(target) &&
            await _vault.read(key: _journalKey) == raw,
      );
      await _vault.delete(key: _journalKey);
      _id = id;
      _epoch = from + 1;
      _cursor = echo['seq'] as int;
      _current = target;
      return;
    }
    await _tree(
      id,
      from,
      previous ?? target,
      subset: previous == null ? {local} : null,
    );
    _check(
      await _fingerprint(id) == record['fingerprint'] &&
          (await _verified()).same(target),
    );
    _id = id;
    _epoch = from;
    _cursor = through;
    _current = previous;
    _proposed = target;
    _out = out;
  });

  GroupLeaf get local =>
      (account: store.accountId, device: store.localDeviceId);
  final _known = <String, DeviceDirectory>{};
  GroupRoster? _current;
  Uint8List? _id;
  int _epoch = 0, _cursor = 0;
  bool _busy = false, _failed = false;
  GroupEnvelope? _out;
  GroupRoster? _proposed;
  String? get groupId => _id == null ? null : base64Encode(_id!);
  int get epoch => _epoch;
  int get cursor => _cursor;
  bool get pending => _out != null;

  // Invalidate outstanding leases synchronously before an MLS transition.
  // Never reuse a previous lease after a failed or conflicting attempt.
  final _mediaRevision = ValueNotifier<int>(0);
  bool _mediaEpochConflict = false;
  ValueListenable<int> get mediaRevision => _mediaRevision;

  Future<T> _run<T>(Future<T> Function() task) async {
    if (_busy || _failed) throw StateError('Group unavailable');
    _busy = true;
    try {
      return await task();
    } finally {
      if (_failed) _mediaRevision.value++;
      _busy = false;
    }
  }

  Uint8List _identity(GroupLeaf member) => utf8.encode(
    jsonEncode([
      'grchat.group.v1',
      store.serverId,
      dmId,
      owner,
      member.account,
      member.device,
    ]),
  );

  GroupLeaf _credential(Uint8List? bytes) {
    _check(bytes != null);
    final credential = MlsCredential.deserialize(bytes: bytes!);
    try {
      final identity = credential.identity();
      final row = jsonDecode(utf8.decode(identity)) as List;
      _check(credential.credentialType() == 1 && row.length == 6);
      final result = (account: row[4] as String, device: row[5] as String);
      _check(base64Encode(_identity(result)) == base64Encode(identity));
      return result;
    } finally {
      credential.dispose();
    }
  }

  Future<GroupRoster> _verified() async {
    final target = approved();
    _check(
      target.leaves.contains(local) &&
          target.directories.containsKey(owner) &&
          target.trusts(local, store.localMlsPublicKey),
    );
    for (final d in target.directories.values) {
      _check(d.serverId == store.serverId);
      final old = _known[d.accountId];
      if (old != null && old.head != d.head) await old.advance(d.encoded);
    }
    _check(
      (await store.load())?.head == target.head(local.account) &&
          target.same(approved()),
    );
    _known.addAll(target.directories);
    return target;
  }

  Future<Map<GroupLeaf, int>> _tree(
    Uint8List id,
    int expected,
    GroupRoster roster, {
    Set<GroupLeaf>? subset,
  }) async {
    _check(
      await engine.groupCiphersuite(groupIdBytes: id) == _suite &&
          await engine.groupEpoch(groupIdBytes: id) == BigInt.from(expected) &&
          await engine.groupIsActive(groupIdBytes: id),
    );
    final entries = await engine.groupMembers(groupIdBytes: id);
    final want = subset ?? roster.leaves;
    _check(entries.length == want.length);
    final indices = <GroupLeaf, int>{};
    for (final m in entries) {
      final leaf = _credential(m.credential);
      _check(
        want.contains(leaf) &&
            !indices.containsKey(leaf) &&
            roster.trusts(leaf, m.signatureKey),
      );
      indices[leaf] = m.index;
    }
    _check(indices[local] == await engine.groupOwnIndex(groupIdBytes: id));
    return indices;
  }

  Future<T> _sign<T>(GroupRoster roster, Future<T> Function(Uint8List) use) =>
      store.withLocalMlsSigner(roster.head(local.account)!, use);

  Future<Uint8List> keyPackage() => _run(() async {
    _check(_id == null);
    final roster = await _verified();
    final kp = await _sign(
      roster,
      (signer) => engine.createKeyPackageWithOptions(
        ciphersuite: _suite,
        signerBytes: signer,
        credentialIdentity: _identity(local),
        signerPublicKey: store.localMlsPublicKey,
        options: KeyPackageOptions(
          lastResort: false,
          capabilities: _capabilities(),
        ),
      ),
    );
    return kp.keyPackageBytes;
  });

  Future<Uint8List> _create(Uint8List signer) async =>
      (await engine.createGroupWithBuilder(
        config: _config(),
        signerBytes: signer,
        signerPublicKey: store.localMlsPublicKey,
        credentialIdentity: _identity(local),
        capabilities: _capabilities(),
      )).groupId;

  /// Validate untrusted KeyPackages by inspecting a throwaway OpenMLS tree
  /// before emitting any Welcome. No provisional secret leaves this engine.
  Future<void> _validatePackages(
    Uint8List signer,
    GroupRoster target,
    Set<GroupLeaf> additions,
    List<Uint8List> packages,
  ) async {
    _check(
      additions.length == packages.length &&
          packages.every((b) => b.isNotEmpty && b.length <= 32768),
    );
    if (packages.isEmpty) return;
    final id = await _create(signer);
    try {
      await engine.addMembers(
        groupIdBytes: id,
        signerBytes: signer,
        keyPackagesBytes: packages,
      );
      await _tree(id, 1, target, subset: {local, ...additions});
    } finally {
      await engine.deleteGroup(groupIdBytes: id);
    }
  }

  Future<void> change({
    required int expectedEpoch,
    List<Uint8List> packages = const [],
  }) => _run(() async {
    _check(local.account == owner && !pending && expectedEpoch == epoch);
    if (!ephemeral) _check(await _vault.read(key: _journalKey) == null);
    _mediaRevision.value++;
    _check(packages.length <= 31 && packages.every((b) => b.length <= 32768));
    final snapshot = packages.map(Uint8List.fromList).toList();
    final target = await _verified();
    final before = _current;
    final indices = before == null
        ? {local: 0}
        : await _tree(_id!, epoch, before);
    final additions = target.leaves.difference(indices.keys.toSet());
    final removals = indices.keys.toSet().difference(target.leaves);
    _check(!removals.contains(local) && (epoch > 0 || additions.isNotEmpty));
    final op = newClientRequestId();
    final result = await _sign(target, (signer) async {
      await _validatePackages(signer, target, additions, snapshot);
      _failed = true;
      _id ??= await _create(signer);
      return engine.flexibleCommit(
        groupIdBytes: _id!,
        signerBytes: signer,
        options: FlexibleCommitOptions(
          addKeyPackages: snapshot,
          removeIndices: Uint32List.fromList(
            removals.map((l) => indices[l]!).toList(),
          ),
          forceSelfUpdate: true,
          consumePendingProposals: false,
          createGroupInfo: false,
          useRatchetTreeExtension: true,
          keepPending: true,
        ),
      );
    });
    _check((result.welcome != null) == additions.isNotEmpty);
    await _queue(target, op, 'commit', result.commit, result.welcome);
  });

  Future<void> sendText(String text) => _run(() async {
    final target = await _verified();
    _check(
      _current?.same(target) == true &&
          !pending &&
          text.trim().isNotEmpty &&
          utf8.encode(text).length <= 4096,
    );
    await _tree(_id!, epoch, target);
    final op = newClientRequestId();
    final result = await _sign(
      target,
      (signer) => engine.createMessage(
        groupIdBytes: _id!,
        signerBytes: signer,
        message: utf8.encode(jsonEncode([dmId, groupId, epoch, op, text])),
      ),
    );
    await _queue(target, op, 'app', result.ciphertext, null);
  });

  Future<void> _queue(
    GroupRoster target,
    String op,
    String kind,
    Uint8List payload,
    Uint8List? welcome,
  ) async {
    _check(
      payload.isNotEmpty &&
          payload.length <= 32768 &&
          (welcome?.length ?? 0) <= 32768,
    );
    final out = <String, dynamic>{
      'dm_id': dmId,
      'group_id': groupId,
      'device_id': local.device,
      'op_id': op,
      'kind': kind,
      'epoch': epoch + (kind == 'commit' ? 1 : 0),
      'payload': base64Encode(payload),
      if (welcome != null) 'welcome': base64Encode(welcome),
    };
    if (kind == 'commit' && !ephemeral) await _recordChange(target, out);
    _proposed = target;
    _out = out;
    _failed = false;
    await _flush();
  }

  Future<void> retry() => _run(_flush);
  Future<void> _flush() async {
    final out = _out!;
    _check((await _verified()).same(_proposed!));
    final ack = await request('secure_group_send', Map.of(out));
    if (ack['type'] == 'error' && ack['code'] == 'EPOCH_CONFLICT') {
      _mediaEpochConflict = true;
      _mediaRevision.value++;
      if (out['kind'] == 'commit') {
        _failed = true;
        await engine.clearPendingCommit(groupIdBytes: _id!);
        if (!ephemeral) await _vault.delete(key: _journalKey);
        _failed = false;
      }
      _out = null;
      _proposed = null;
      throw StateError('Epoch conflict, synchronize before retrying');
    }
    _check(ack['type'] == 'secure_group_send' && (ack['seq'] as int) > cursor);
    // Keep the pending commit until its exact echo reaches the ordered reader.
  }

  Future<List<GroupEnvelope>> page({String? invitation}) => _run(() async {
    final id = groupId ?? invitation;
    _check(id != null);
    return _page(id!, cursor);
  });

  Future<List<GroupEnvelope>> _page(String id, int after) async {
    final reply = await request('secure_group_page', {
      'dm_id': dmId,
      'group_id': id,
      'after': after,
    });
    _check(reply['type'] == 'secure_group_page' && reply['has_more'] is bool);
    final events = (reply['events'] as List).cast<GroupEnvelope>();
    var last = after;
    for (final e in events) {
      _check(
        e['dm_id'] == dmId && e['group_id'] == id && (e['seq'] as int) > last,
      );
      last = e['seq'] as int;
    }
    return events;
  }

  static bool _exactEcho(GroupEnvelope out, GroupEnvelope echo) =>
      out.containsKey('welcome') == echo.containsKey('welcome') &&
      out.entries.every((field) => echo[field.key] == field.value);

  Future<String> _fingerprint(Uint8List id) async {
    final auth = await engine.groupEpochAuthenticator(groupIdBytes: id);
    try {
      return sha256.convert(auth).toString().toUpperCase();
    } finally {
      auth.fillRange(0, auth.length, 0);
    }
  }

  /// Compare this public fingerprint with the owner over an independent channel.
  /// Never place the epoch authenticator itself in a directory or envelope.
  Future<String> fingerprint() => _run(() async {
    final target = await _verified();
    _check(!pending && _current?.same(target) == true);
    await _tree(_id!, epoch, target);
    return _fingerprint(_id!);
  });

  /// Only reopen a settled checkpoint restored from local protected storage.
  /// This operation cannot repair a partially delivered commit.
  Future<void> reopen({
    required String expectedGroup,
    required int expectedEpoch,
    required String expectedFingerprint,
    required int through,
  }) => _run(() async {
    _check(_id == null && expectedEpoch > 0 && through > 0);
    if (!ephemeral) _check(await _vault.read(key: _journalKey) == null);
    final target = await _verified();
    final id = base64Decode(expectedGroup);
    _check(
      base64Encode(id) == expectedGroup && id.isNotEmpty && id.length <= 64,
    );
    await _tree(id, expectedEpoch, target);
    _check(
      await _fingerprint(id) == expectedFingerprint &&
          (await _verified()).same(target),
    );
    _id = id;
    _epoch = expectedEpoch;
    _cursor = through;
    _current = target;
  });

  Future<void> join(
    GroupEnvelope event, {
    required String expectedGroup,
    required String expectedFingerprint,
    required int expectedEpoch,
  }) => _run(() async {
    final e = Map<String, dynamic>.of(event);
    final target = await _verified();
    _check(
      expectedFingerprint.length == 64 &&
          _id == null &&
          e['dm_id'] == dmId &&
          e['group_id'] == expectedGroup &&
          e['kind'] == 'commit' &&
          e['user_id'] == owner &&
          target.leaves.contains((
            account: owner,
            device: e['device_id'] as String,
          )) &&
          e['epoch'] == expectedEpoch &&
          expectedEpoch > 0 &&
          (e['seq'] as int) > 0,
    );
    final welcome = base64Decode(e['welcome'] as String);
    _check(welcome.isNotEmpty && welcome.length <= 32768);
    final preview = await engine.inspectWelcome(
      config: _config(),
      welcomeBytes: welcome,
    );
    _check(
      preview.ciphersuite == _suite &&
          preview.pskCount == 0 &&
          preview.epoch == BigInt.from(expectedEpoch) &&
          base64Encode(preview.groupId) == expectedGroup,
    );
    _failed = true;
    await _sign(
      target,
      (signer) => engine.joinGroupFromWelcome(
        config: _config(),
        welcomeBytes: welcome,
        signerBytes: signer,
      ),
    );
    await _tree(preview.groupId, expectedEpoch, target);
    _check(
      await _fingerprint(preview.groupId) == expectedFingerprint &&
          (await _verified()).same(target),
    );
    _id = preview.groupId;
    _current = target;
    _epoch = expectedEpoch;
    _cursor = e['seq'] as int;
    _failed = false;
  });

  /// The relay only hints at sender and epoch. Check the encrypted sender
  /// credential, leaf index and application binding before changing the ratchet.
  Future<String?> receive(GroupEnvelope row) => _run(() async {
    final e = Map<String, dynamic>.of(row);
    final target = await _verified();
    final indices = _current == null
        ? {local: 0}
        : await _tree(_id!, epoch, _current!);
    final author = (
      account: e['user_id'] as String,
      device: e['device_id'] as String,
    );
    final commit = e['kind'] == 'commit';
    if (commit) _mediaRevision.value++;
    _check(
      (commit || e['kind'] == 'app') &&
          e['dm_id'] == dmId &&
          e['group_id'] == groupId &&
          e['epoch'] == epoch + (commit ? 1 : 0) &&
          (e['seq'] as int) > cursor &&
          indices.containsKey(author) &&
          target.leaves.contains(author) &&
          (commit ? author.account == owner : _current!.same(target)),
    );
    final payload = base64Decode(e['payload'] as String);
    _check(payload.isNotEmpty && payload.length <= 32768);
    String? text;
    if (author == local) {
      _check(_out != null && _proposed!.same(target) && _exactEcho(_out!, e));
      _failed = true;
      if (commit) {
        // Persist the precise pre-merge cursor: earlier application events
        // might have arrived between queueing and reading our own commit.
        if (!ephemeral) {
          await _recordChange(target, _out!, accepted: e['seq'] as int);
        }
        await engine.mergePendingCommit(groupIdBytes: _id!);
      }
      _out = null;
      _proposed = null;
    } else {
      _check(!commit || !pending);
      final preview = await engine.inspectMessage(
        groupIdBytes: _id!,
        messageBytes: payload,
      );
      _check(
        preview.messageEpoch == BigInt.from(epoch) &&
            preview.sender?.kind == MlsSenderKind.member &&
            preview.sender?.index == indices[author] &&
            _credential(preview.senderCredential) == author,
      );
      if (commit) {
        final info = preview.stagedCommitInfo!;
        _check(
          preview.messageType == ProcessedMessageType.stagedCommit &&
              _credential(info.committerCredential) == author &&
              !info.selfRemoved &&
              info.pskCount == 0 &&
              info.externalSenders.isEmpty &&
              info.groupContextExtensions.isEmpty,
        );
        final add = target.leaves.difference(indices.keys.toSet());
        final remove = indices.keys
            .where((leaf) => !target.leaves.contains(leaf))
            .map((leaf) => indices[leaf])
            .toSet();
        _check(
          info.addCredentials.length == add.length &&
              info.removeIndices.length == remove.length &&
              info.proposals.length == add.length + remove.length,
        );
        for (final proposal in info.proposals) {
          _check(
            !proposal.byReference && proposal.senderIndex == indices[author],
          );
          if (proposal.proposalType == MlsProposalType.add) {
            final leaf = proposal.leaf!;
            final added = _credential(leaf.credential);
            _check(
              add.remove(added) && target.trusts(added, leaf.signatureKey),
            );
          } else {
            _check(
              proposal.proposalType == MlsProposalType.remove &&
                  remove.remove(proposal.affectedMember!.index),
            );
          }
        }
        _check(add.isEmpty && remove.isEmpty);
      } else {
        _check(preview.messageType == ProcessedMessageType.application);
        final body =
            jsonDecode(utf8.decode(preview.applicationMessage!)) as List;
        _check(
          body.length == 5 &&
              body[0] == dmId &&
              body[1] == groupId &&
              body[2] == epoch &&
              body[3] == e['op_id'],
        );
        text = body[4] as String;
        _check(text.trim().isNotEmpty && utf8.encode(text).length <= 4096);
      }
      _failed = true;
      await engine.processMessage(groupIdBytes: _id!, messageBytes: payload);
    }
    if (commit) {
      await _tree(_id!, epoch + 1, target);
      _epoch++;
      _mediaEpochConflict = false;
      _current = target;
    }
    _check((await _verified()).same(target));
    if (commit && author == local && !ephemeral) {
      await _vault.delete(key: _journalKey);
    }
    _cursor = e['seq'] as int;
    _failed = false;
    return text;
  });

  /// Hand only the current, verified epoch to a scoped media key consumer.
  Future<Uint8List> roomKey(String callId) => _run(() async {
    final roster = await _verified();
    _check(
      callId.isNotEmpty &&
          callId.length <= 128 &&
          !_mediaEpochConflict &&
          !pending &&
          _current?.same(roster) == true,
    );
    await _tree(_id!, epoch, roster);
    final result = await engine.exportSecret(
      groupIdBytes: _id!,
      label: 'grchat.group.media.v1',
      context: utf8.encode(
        jsonEncode([store.serverId, dmId, groupId, epoch, callId]),
      ),
      keyLength: 32,
    );
    try {
      _check((await _verified()).same(roster));
      return result;
    } catch (_) {
      result.fillRange(0, result.length, 0);
      rethrow;
    }
  });
}
