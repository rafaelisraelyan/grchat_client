import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/providers.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/call/call_state.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/media/media_cache_provider.dart';
import 'package:grchat_client/src/media/media_disk_cache.dart';
import 'package:grchat_client/src/media/media_playback.dart';
import 'package:grchat_client/src/media/player/global_player.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';
import 'package:riverpod/riverpod.dart';

typedef _Json = Map<String, dynamic>;
const _size = 29674;
final _bytes = Uint8List.fromList(List.generate(_size, (i) => i % 251));
final _digest = sha256.convert(_bytes).toString();

_Json _item(
  String id, {
  String? channel,
  String dm = 'a',
  bool voice = false,
}) => {
  'message_id': id,
  if (channel == null) 'dm_id': dm else 'channel_id': channel,
  'kind': channel != null
      ? 'post'
      : voice
      ? 'voice_message'
      : 'text',
  'attachments': [
    {
      'file_id': 'file-$id',
      'mime': voice ? 'audio/mp4' : 'audio/mpeg',
      'filename': '$id.${voice ? "m4a" : "mp3"}',
      'size_bytes': _size,
    },
  ],
  if (voice)
    'media': {
      'v': 1,
      'kind': 'voice_message',
      'duration_ms': 3500,
      'waveform': [1, 2, 3],
      'sha256': _digest,
    },
};

_Json _index(_Json row) => {
  ...row['attachments'].first as _Json,
  'message_id': row['message_id'],
  'attachment_id': 'idx-${row["message_id"]}',
  'message_kind': row['kind'],
  'media_kind': row['media']?['kind'],
};

final _first = DmThread(
  id: 'a',
  isGroup: false,
  members: [DmMember(userId: 'peer', nick: 'Первый')],
);
final _second = DmThread(
  id: 'b',
  isGroup: false,
  members: [DmMember(userId: 'other', nick: 'Второй')],
);
final _post = Channel(id: 'feed', name: 'Эфир', type: 'broadcast');
final _alpha = DmScope(_first, 'me');
final _beta = DmScope(_second, 'me');

/// In-memory protocol peer, with real ChatRepository, FileApi, cache and
/// MediaPlayback. No file transfer method or access decisions are mocked.
class _Peer extends GrchatConnection {
  final rows = <String, _Json>{
    'one': _item('one'),
    'two': _item('two'),
    'voice': _item('voice', voice: true),
    'three': _item('three', dm: 'b'),
    'older': _item('older'),
    'post': _item('post', channel: 'feed', voice: true),
  };
  final events = StreamController<_Json>.broadcast(sync: true);
  final updates = StreamController<ConnStatus>.broadcast(sync: true);
  final downloads = <String>[];
  final reads = <String>[];
  final cursors = <String?>[];
  final grants = <String, String>{};
  var transfers = true;
  var validHash = true;
  int cancelled = 0;
  bool indexTyped = true;
  String? deny;
  int generation = 1;
  String endpoint = 'player-fixture';
  Uint8List payload = _bytes;
  Completer<void>? readBarrier;
  Completer<void>? indexBarrier;
  Completer<void>? contextBarrier;
  final contexts = <String>[];

  @override
  bool get isOpen => generation > 0;
  @override
  int get socketGeneration => generation;
  @override
  String get cacheEndpoint => endpoint;
  @override
  Stream<_Json> get pushes => events.stream;
  @override
  Stream<ConnStatus> get status => updates.stream;

  Message message(String id) => Message.fromJson(rows[id]!);
  AttachmentIndexEntry entry(String id) =>
      AttachmentIndexEntry.fromJson(_index(rows[id]!));
  @override
  Future<_Json> request(
    String type, {
    String? reqId,
    _Json fields = const {},
  }) async {
    final transfer = fields['transfer_id'];
    switch (type) {
      case 'ping':
        return {
          'type': 'pong',
          'message_reply_v': 1,
          if (transfers) 'file_transfer_v': 1,
        };
      case 'message_context':
        final id = fields['message_id'] as String;
        contexts.add(id);
        final row = rows[id];
        final result =
            row == null ||
                deny != null ||
                row['channel_id'] != fields['channel_id'] ||
                row['dm_id'] != fields['dm_id']
            ? <String, dynamic>{'type': 'error', 'code': deny ?? 'NOT_MEMBER'}
            : <String, dynamic>{
                'type': 'message_context',
                'messages': [row],
              };
        await contextBarrier?.future;
        return result;
      case 'attachments_index':
        final cursor = fields['before_id'] as String?;
        cursors.add(cursor);
        expect(fields['kind'], 'file');
        final data = [
          for (final m in rows.values)
            if (m['dm_id'] == fields['dm_id'] &&
                m['channel_id'] == fields['channel_id'])
              _index(m),
        ];
        if (fields['channel_id'] == 'feed' && !indexTyped) {
          data.first.remove('media_kind');
        }
        final more = cursor == null && data.length > 3;
        await indexBarrier?.future;
        return {
          'type': 'attachments',
          'attachments': cursor != null
              ? data.skip(3).toList()
              : data.take(3).toList(),
          'has_more': more,
        };
      case 'file_get':
        final id = fields['file_id'] as String;
        final row = rows[id.substring(5)]!;
        downloads.add(id);
        final file = row['attachments'].first as _Json;
        grants[transfer as String] = id;
        return {
          'type': 'file_begin',
          ...file,
          'transfer_id': transfer,
          'total_chunks': 2,
          'hash': 'sha256',
          'window': 1,
        };
      case 'file_read':
        final index = fields['index'] as int;
        final id = grants[transfer]!;
        reads.add('$id:$index');
        if (index == 1) await readBarrier?.future;
        return {
          'type': 'file_data',
          'index': index,
          'file_id': id,
          'transfer_id': transfer,
          'data': base64Encode(
            index == 0 ? payload.sublist(0, 24576) : payload.sublist(24576),
          ),
          'end': index == 1,
          if (index == 1)
            'sha256': validHash ? sha256.convert(payload).toString() : '0' * 64,
        };
      case 'file_cancel':
        cancelled++;
        grants.remove(transfer);
        return {'type': 'ok'};
      default:
        throw StateError('Unexpected command $type');
    }
  }

  @override
  Future<void> dispose() async {
    await events.close();
    await updates.close();
    await super.dispose();
  }
}

class _Home extends HomeState {
  _Home(this.peer);
  final _Peer peer;
  int selected = 0;
  @override
  int get selectionRevision => selected;
  @override
  HomeData build() => HomeData(
    scope: _alpha,
    dms: [_first, _second],
    myChannels: [_post],
    messages: [peer.message('one'), peer.message('voice'), peer.message('two')],
    loading: false,
  );
  void open(Scope scope) {
    selected++;
    state = state.copyWith(scope: scope, messages: []);
  }

  void revokeA() => state = state.copyWith(dms: [_second]);

  @override
  Future<void> openByKey(String key) async =>
      open(key == 'd:a' ? _alpha : _beta);
}

class _Call extends CallState {
  void set(bool enabled) => state = enabled
      ? ActiveCall(
          callId: 'call',
          peerNick: 'test',
          video: false,
          outgoing: false,
          phase: CallPhase.ringing,
        )
      : null;
}

class _Decoder implements AudioPlayer {
  _Decoder(this.actions);
  final List<String> actions;
  final completed = StreamController<void>.broadcast(sync: true);
  final positions = StreamController<Duration>.broadcast(sync: true);
  @override
  double volume = 1;
  double speed = 1;
  String? opened;
  Completer<void>? seekBarrier;
  Completer<void>? resumeBarrier;
  bool released = false;
  @override
  Stream<void> get onPlayerComplete => completed.stream;
  @override
  Stream<Duration> get onPositionChanged => positions.stream;
  @override
  Future<void> setReleaseMode(ReleaseMode mode) async {}
  @override
  Future<void> setSource(Source source) async {
    if (source is BytesSource) {
      actions.add('private');
      return;
    }
    expect(source, isA<DeviceFileSource>());
    final path = (source as DeviceFileSource).path;
    expect(await File(path).exists(), isTrue);
    opened = (await sha256.bind(File(path).openRead()).first).toString();
    actions.add('load');
  }

  @override
  Future<void> setVolume(double value) async => volume = value;
  @override
  Future<void> setPlaybackRate(double value) async => speed = value;
  @override
  Future<void> resume() async {
    actions.add('resume');
    await resumeBarrier?.future;
  }

  @override
  Future<void> pause() async => actions.add('pause');
  @override
  Future<void> seek(Duration target) async {
    actions.add('seek');
    await seekBarrier?.future;
  }

  @override
  Future<Duration?> getDuration() async => const Duration(seconds: 5);
  @override
  Future<void> dispose() async {
    actions.add('dispose');
    released = true;
    await completed.close();
    await positions.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _until(bool Function() check, {String Function()? reason}) async {
  for (var n = 0; n < 180 && !check(); n++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(check(), isTrue, reason: reason?.call());
}

void main() {
  late Directory folder;
  late Directory cacheRoot;
  late ProviderContainer app;
  late _Peer peer;
  late _Home home;
  late GlobalPlayer player;
  late _Call call;
  late List<_Decoder> devices;
  late List<String> actions;
  late File local;
  GlobalPlayerState state() => app.read(globalPlayerProvider);
  Future<void> start(String id) {
    final row = peer.message(id);
    return player.play(row, row.attachments.single);
  }

  Future<List<File>> tracks() async {
    if (!await cacheRoot.exists()) return [];
    return cacheRoot
        .list(recursive: true)
        .where(
          (f) =>
              f is File && (f.path.endsWith('.m4a') || f.path.endsWith('.mp3')),
        )
        .cast<File>()
        .toList();
  }

  Future<void> drained() async {
    for (var i = 0; i < 80 && (await tracks()).isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await tracks(), isEmpty);
  }

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('player-unit-');
    cacheRoot = Directory.fromUri(folder.uri.resolve('cache/'));
    local = await File.fromUri(folder.uri.resolve('local.wav'))
        .writeAsBytes(_bytes);
    peer = _Peer();
    home = _Home(peer);
    devices = [];
    actions = [];
    call = _Call();
    app = ProviderContainer(
      overrides: [
        connectionProvider.overrideWithValue(peer),
        homeStateProvider.overrideWith(() => home),
        mediaDiskCacheProvider.overrideWithValue(
          MediaDiskCache(root: () async => cacheRoot),
        ),
        mediaAudioPlayerFactoryProvider.overrideWithValue(() {
          final decoder = _Decoder(actions);
          devices.add(decoder);
          return decoder;
        }),
        callStateProvider.overrideWith(() => call),
      ],
    );
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'me', nick: 'Me', token: ''));
    player = app.read(globalPlayerProvider.notifier);
    await app.read(messageFeaturesProvider.future);
  });
  tearDown(() async {
    await player.stop();
    await app.read(mediaPlaybackProvider.notifier).stop();
    app.dispose();
    await peer.dispose();
    await folder.delete(recursive: true);
  });

  test(
    'music index pages, immutable queue, navigation and explicit transport',
    () async {
      await start('one');
      await _until(() => state().queue.length == 3);
      expect(peer.cursors, [null, 'idx-voice']);
      expect(state().queue.map((t) => t.messageId), ['older', 'one', 'two']);
      expect(() => state().queue.clear(), throwsUnsupportedError);
      expect(state().current?.sourceTitle, 'Первый');
      expect(state().index, 1);
      expect(state().duration.inSeconds, 5);
      expect(state().canNext && state().canPrevious, isTrue);
      expect(state().canOpenSource, isTrue);
      expect(peer.downloads, ['file-one']);
      expect(peer.reads, ['file-one:0', 'file-one:1']);
      final queue = state().queue;
      devices.single.positions.add(const Duration(seconds: 2));
      expect(state().position.inSeconds, 2);
      expect(state().queue, same(queue));
      home.open(_beta);
      expect(state().phase, MediaPlaybackPhase.playing);
      PlayerTrack? revealed;
      expect(await player.openSource(reveal: (t) => revealed = t), isTrue);
      expect(revealed?.dmId, 'a');
      expect(revealed?.channelId, isNull);
      expect(app.read(homeStateProvider).scope?.key, 'd:a');
      await player.next();
      expect(state().current?.messageId, 'two');
      expect(actions, ['load', 'resume', 'dispose', 'load', 'resume']);
      devices.last.completed.add(null);
      await Future<void>.delayed(Duration.zero);
      expect(state().phase, MediaPlaybackPhase.complete);
      expect(actions.where((e) => e == 'resume'), hasLength(2));
      await player.previous();
      expect(peer.downloads, ['file-one', 'file-two']);
      expect(peer.contexts.where((e) => e == 'one').length, greaterThan(1));
    },
  );

  test('manual order, play index, shuffle restoration and removal never auto-start', () async {
    await player.playIndex(_beta, peer.entry('three'));
    expect(state().current?.title, 'three.mp3');
    expect(player.enqueueIndex(_beta, peer.entry('three')), isFalse);
    expect(player.enqueueLocal(local), isTrue);
    expect(player.enqueueIndex(_alpha, peer.entry('one')), isTrue);
    expect(player.enqueueIndex(_alpha, peer.entry('voice')), isFalse);
    expect(devices, hasLength(1));
    player.move(2, 0);
    final order = state().queue;
    expect(state().index, 1);
    player.toggleShuffle();
    expect(state().queue, isNot(orderedEquals(order)));
    expect(state().current?.messageId, 'three');
    player.toggleShuffle();
    expect(state().queue, orderedEquals(order));
    await player.removeAt(1);
    expect(devices.single.released, isTrue);
    expect(state().phase, MediaPlaybackPhase.paused);
    expect(state().current?.isLocal, isTrue);
    expect(await player.openSource(), isFalse);
    await player.toggle();
    expect(devices.last.released, isFalse);
    await player.stop();
    expect(state().queue, isEmpty);
    expect(await local.readAsBytes(), _bytes);
  });

  test(
    'voice cannot leak rate, metadata or repeat into music and vice versa',
    () async {
      await start('voice');
      expect(state().current?.isVoice, isTrue);
      expect(state().queue, hasLength(1));
      expect(player.enqueueLocal(local), isFalse);
      await player.setRate(1.5);
      await player.setRate(4);
      expect(devices.last.speed, 1.5);
      player.cycleRepeat();
      expect(state().repeat, PlayerRepeat.off);
      await player.setVolume(.25);
      await start('two');
      expect(state().current?.isVoice, isFalse);
      expect(state().rate, 1);
      expect(devices.last.speed, 1);
      expect(devices.last.volume, .25);
      await player.toggleMute();
      expect(devices.last.volume, 0);
      await player.toggleMute();
      expect(devices.last.volume, .25);
      await player.setRate(2);
      expect(devices.last.speed, 1);
      await start('voice');
      expect(state().queue, hasLength(1));
      expect(state().rate, 1.5);
    },
  );

  test(
    'repeat is opt-in and explicit stop wins a completion callback',
    () async {
      await start('one');
      await _until(() => state().queue.length == 3);
      player.cycleRepeat();
      expect(state().repeat, PlayerRepeat.all);
      devices.last.completed.add(null);
      await _until(
        () =>
            state().current?.messageId == 'two' &&
            state().phase == MediaPlaybackPhase.playing,
      );
      player.cycleRepeat();
      expect(state().repeat, PlayerRepeat.one);
      devices.last.completed.add(null);
      await _until(() => actions.where((e) => e == 'resume').length == 3);
      expect(state().current?.messageId, 'two');
      expect(actions, contains('seek'));
      devices.last.completed.add(null);
      await player.stop();
      expect(state().current, isNull);
      expect(devices, hasLength(2));
    },
  );

  test('a brief ring cancels a repeat already queued at completion', () async {
    await start('one');
    await _until(() => state().queue.length == 3);
    player.cycleRepeat();
    final device = devices.single;
    final played = actions.where((e) => e == 'resume').length;
    device.completed.add(null);
    expect(state().phase, MediaPlaybackPhase.complete);
    call.set(true);
    call.set(false);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(state().current?.messageId, 'one');
    expect(state().phase, MediaPlaybackPhase.complete);
    expect(actions.where((e) => e == 'resume'), hasLength(played));
    expect(devices.single, same(device));
  });

  test(
    'pause for calls at load, active playback and replay, no automatic resume',
    () async {
      peer.readBarrier = Completer();
      final pending = start('one');
      await _until(() => peer.reads.length == 2);
      expect(devices, isEmpty);
      call.set(true);
      expect(state().inCall, isTrue);
      peer.readBarrier!.complete();
      await pending;
      expect(peer.cancelled, 1);
      expect(devices, isEmpty);
      expect(state().phase, MediaPlaybackPhase.paused);
      await drained();
      await player.toggle();
      expect(devices, isEmpty);
      call.set(false);
      expect(state().phase, MediaPlaybackPhase.paused);
      await player.toggle();
      expect(state().phase, MediaPlaybackPhase.playing);
      call.set(true);
      await _until(
        () => actions.last == 'pause',
        reason: () => 'pause $actions ${state().phase} call=${state().inCall}',
      );
      call.set(false);
      await Future<void>.delayed(Duration.zero);
      expect(state().phase, MediaPlaybackPhase.paused);
      expect(actions.where((e) => e == 'resume'), hasLength(1));
      await player.toggle();
      devices.last.completed.add(null);
      devices.last.seekBarrier = Completer();
      final restart = player.toggle();
      await _until(
        () => actions.last == 'seek',
        reason: () => 'seek $actions ${state().phase} call=${state().inCall}',
      );
      call.set(true);
      devices.last.seekBarrier!.complete();
      await restart;
      await _until(
        () => devices.last.released,
        reason: () =>
            'release $actions ${state().phase} call=${state().inCall}',
      );
      expect(actions.where((e) => e == 'resume'), hasLength(2));
    },
  );

  test('explicit cancellation before final digest closes the transfer and staging file', () async {
    peer.readBarrier = Completer();
    final pending = start('one');
    await _until(() => peer.reads.length == 2);
    expect(state().phase, MediaPlaybackPhase.loading);
    expect(devices, isEmpty);
    await player.toggle();
    peer.readBarrier!.complete();
    await pending;
    await drained();
    expect(state().phase, MediaPlaybackPhase.paused);
    expect(devices, isEmpty);
    expect(peer.cancelled, 1);
    expect(peer.grants, isEmpty);
  });

  test('reject corrupt transfer and modified same-size cached data before decoding', () async {
    peer.validHash = false;
    await start('one');
    expect(state().phase, MediaPlaybackPhase.failed);
    expect(devices, isEmpty);
    await drained();
    peer.validHash = true;
    await player.toggle();
    expect(state().phase, MediaPlaybackPhase.playing);
    await player.stop();
    final cached = (await tracks()).single;
    await cached.writeAsBytes(Uint8List(_size));
    await start('one');
    expect(devices, hasLength(1));
    expect(state().phase, MediaPlaybackPhase.failed);
    await drained();
    await player.toggle();
    expect(peer.downloads, hasLength(3));
    expect(state().phase, MediaPlaybackPhase.playing);
  });

  test('deletion removes exact file while other queues and unrelated playback survive', () async {
    await start('one');
    await _until(() => state().queue.length == 3);
    expect(player.enqueueIndex(_beta, peer.entry('three')), isTrue);
    peer.events.add({'type': 'message_deleted', 'message_id': 'two'});
    expect(state().queue.map((t) => t.messageId), ['older', 'one', 'three']);
    expect(state().phase, MediaPlaybackPhase.playing);
    home.open(_beta);
    home.revokeA();
    expect(state().current?.messageId, 'three');
    expect(state().queue, hasLength(1));
    expect(state().phase, MediaPlaybackPhase.paused);
    await _until(() => devices.single.released);
    await drained();
    expect(devices, hasLength(1));
  });

  test('a revoked loaded message or server denial never opens a source on a new scope', () async {
    await start('one');
    home.open(_beta);
    peer.deny = 'NOT_MEMBER';
    var reveals = 0;
    expect(await player.openSource(reveal: (_) => reveals++), isFalse);
    expect(reveals, 0);
    expect(home.selected, 1);
    expect(state().queue, isEmpty);
    await drained();
    peer.deny = null;
    await start('three');
    peer.contextBarrier = Completer();
    final count = peer.contexts.length;
    final request = player.openSource(reveal: (_) => reveals++);
    await _until(() => peer.contexts.length > count);
    home.open(_alpha);
    peer.contextBarrier!.complete();
    expect(await request, isFalse);
    expect(reveals, 0);
    expect(app.read(homeStateProvider).scope?.key, 'd:a');
  });

  test('stale context and stale index replies cannot publish after logout or deletion', () async {
    peer.contextBarrier = Completer();
    final pending = start('one');
    await _until(() => peer.contexts.isNotEmpty);
    app.read(sessionProvider.notifier).set(null);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'new', nick: 'new', token: ''));
    peer.contextBarrier!.complete();
    await pending;
    expect(state().queue, isEmpty);
    expect(devices, isEmpty);
    expect(peer.downloads, isEmpty);
    peer.indexBarrier = Completer();
    await start('two');
    await _until(() => peer.cursors.isNotEmpty);
    peer.events.add({'type': 'message_deleted', 'message_id': 'older'});
    peer.indexBarrier!.complete();
    await Future<void>.delayed(Duration.zero);
    expect(state().queue.map((t) => t.messageId), isNot(contains('older')));
    app.read(sessionProvider.notifier).set(null);
    await _until(() => devices.single.released);
    await drained();
    expect(state().queue, isEmpty);
  });

  test(
    'addressed transfer is mandatory for music, with no silent legacy fallback',
    () async {
      peer.transfers = false;
      peer.generation++;
      app.invalidate(messageFeaturesProvider);
      await app.read(messageFeaturesProvider.future);
      await start('one');
      expect(state().phase, MediaPlaybackPhase.failed);
      expect(devices, isEmpty);
      expect(peer.downloads, isEmpty);
    },
  );

  test(
    'only authenticated typed broadcast voice falls back to the ordinary index',
    () async {
      peer.deny = 'NOT_FOUND';
      await start('post');
      expect(state().current?.isVoice, isTrue);
      expect(state().phase, MediaPlaybackPhase.playing);
      expect(state().canOpenSource, isFalse);
      expect(await player.openSource(), isFalse);
      await player.stop();
      peer.indexTyped = false;
      await start('post');
      expect(state().current, isNull);
      expect(peer.downloads, hasLength(1));
      expect(devices, hasLength(1));
      await drained();
    },
  );

  test('the preview decoder preempts without being stopped by a stale queue command', () async {
    await start('one');
    final decoder = app.read(mediaPlaybackProvider.notifier);
    await decoder.playPreview(
      id: 'preview',
      path: local.path,
      durationMs: 3000,
    );
    expect(state().phase, MediaPlaybackPhase.paused);
    expect(app.read(mediaPlaybackProvider).id, 'preview');
    await player.stop();
    expect(devices.last.released, isFalse);
    expect(app.read(mediaPlaybackProvider).phase, MediaPlaybackPhase.playing);
    await decoder.stop();
    expect(devices.last.released, isTrue);
  });

  test('local choice stays local and originals survive failure, cancellation and logout', () async {
    final missing = File.fromUri(folder.uri.resolve('missing.wav'));
    expect(player.enqueueLocal(File('audio.m3u')), isFalse);
    await player.playLocal(missing);
    expect(state().phase, MediaPlaybackPhase.failed);
    expect(state().error, isNot(contains(folder.path)));
    expect(devices, isEmpty);
    await player.playLocal(local);
    expect(state().phase, MediaPlaybackPhase.playing);
    expect(state().current?.title, 'local.wav');
    expect(state().current?.id, isNot(contains(local.path)));
    expect(state().canOpenSource, isFalse);
    await player.setVolume(0);
    expect(devices.last.volume, 0);
    await player.seek(const Duration(seconds: 100));
    expect(state().position.inSeconds, 5);
    app.read(sessionProvider.notifier).set(null);
    await _until(() => devices.last.released);
    expect(state().volume, 1);
    expect(peer.downloads, isEmpty);
    expect(peer.contexts, isEmpty);
    expect(await local.readAsBytes(), _bytes);
  });
  test(
    'equal file IDs on another endpoint and account never reuse prior bytes',
    () async {
      await start('one');
      expect(devices.last.opened, _digest);
      await player.stop();
      peer.endpoint = 'different-fixture';
      peer.generation++;
      peer.payload = Uint8List(_size);
      await start('one');
      expect(devices.last.opened, sha256.convert(peer.payload).toString());
      expect(peer.downloads, hasLength(2));
      app
          .read(sessionProvider.notifier)
          .set(Session(userId: 'new', nick: 'new', token: ''));
      expect(state().current, isNull);
      peer.payload = Uint8List.fromList(List.filled(_size, 17));
      await start('one');
      expect(peer.downloads, hasLength(3));
      expect(devices.last.opened, sha256.convert(peer.payload).toString());
      expect(devices[1].released, isTrue);
    },
  );

  test('replacing the endpoint cancels a stale source navigation even if generations match', () async {
    await start('one');
    final count = peer.contexts.length;
    peer.contextBarrier = Completer();
    var reveals = 0;
    final navigation = player.openSource(reveal: (_) => reveals++);
    await _until(() => peer.contexts.length > count);
    peer.endpoint = 'other-endpoint';
    peer.contextBarrier!.complete();
    expect(await navigation, isFalse);
    expect(reveals, 0);
    expect(state().queue, isEmpty);
    await _until(() => devices.single.released);
  });

  test(
    'offline clears remote items without deleting local choices or resuming',
    () async {
      await start('one');
      expect(player.enqueueLocal(local), isTrue);
      peer.generation = 0;
      peer.updates.add(ConnStatus.offline);
      await _until(() => state().current?.isLocal == true);
      expect(state().queue, hasLength(1));
      expect(state().phase, MediaPlaybackPhase.paused);
      await drained();
      peer.generation = 2;
      peer.updates.add(ConnStatus.connected);
      await Future<void>.delayed(Duration.zero);
      expect(state().phase, MediaPlaybackPhase.paused);
      expect(devices.single.released, isTrue);
      expect(await local.readAsBytes(), _bytes);
    },
  );

  test(
    'explicit DM or session invalidations retire the correct queue',
    () async {
      await start('one');
      expect(player.enqueueLocal(local), isTrue);
      peer.events.add({'type': 'dm_removed', 'dm_id': 'b'});
      expect(state().current?.messageId, 'one');
      peer.events.add({'type': 'dm_removed', 'dm_id': 'a'});
      expect(state().current?.isLocal, isTrue);
      await player.toggle();
      expect(state().phase, MediaPlaybackPhase.playing);
      peer.events.add({'type': 'session_revoked'});
      expect(state().queue, isEmpty);
      await _until(() => devices.last.released);
      await drained();
    },
  );

  test(
    'a stale seek and a queued seek never run on the next decoder',
    () async {
      await start('one');
      final old = devices.single;
      old.seekBarrier = Completer();
      final a = player.seek(const Duration(seconds: 1));
      await _until(() => actions.last == 'seek');
      final b = player.seek(const Duration(seconds: 2));
      final next = player.playLocal(local);
      old.seekBarrier!.complete();
      await Future.wait([a, b, next]);
      expect(actions.where((e) => e == 'seek'), hasLength(1));
      expect(state().current?.isLocal, isTrue);
      expect(state().position, Duration.zero);
      expect(state().phase, MediaPlaybackPhase.playing);
      expect(old.released, isTrue);
    },
  );

  test(
    'a private byte viewer is never adopted or interrupted by global audio',
    () async {
      await start('one');
      final owner = app.read(mediaPlaybackProvider.notifier);
      final bytes = Uint8List.fromList([1, 2, 3, 4]);
      await owner.openSecureAttachment('private:sample', bytes, voice: true);
      expect(state().phase, MediaPlaybackPhase.paused);
      expect(state().current?.messageId, 'one');
      expect(state().canOpenSource, isFalse);
      await player.toggle();
      expect(app.read(mediaPlaybackProvider).id, 'private:sample');
      expect(devices, hasLength(2));
      expect(await tracks(), hasLength(1));
      await owner.stop();
      expect(bytes, [0, 0, 0, 0]);
      expect(state().phase, MediaPlaybackPhase.paused);
      expect(state().canOpenSource, isTrue);
      await player.toggle();
      expect(state().phase, MediaPlaybackPhase.playing);
    },
    skip: !Platform.isWindows,
  );

  test(
    'late network completion cannot replace a local choice or re-enable volume',
    () async {
      peer.readBarrier = Completer();
      final pending = start('one');
      await _until(() => peer.reads.length == 2);
      await player.setVolume(0);
      await player.playLocal(local);
      peer.readBarrier!.complete();
      await pending;
      expect(state().current?.isLocal, isTrue);
      expect(devices.single.volume, 0);
      expect(state().phase, MediaPlaybackPhase.playing);
      expect(peer.cancelled, 1);
      await drained();
    },
  );

  test(
    'changing volume during transfer applies before the first resume',
    () async {
      peer.readBarrier = Completer();
      final pending = start('one');
      await _until(() => peer.reads.length == 2);
      await player.setVolume(0);
      peer.readBarrier!.complete();
      await pending;
      expect(devices.single.volume, 0);
      expect(app.read(mediaPlaybackProvider).muted, isTrue);
    },
  );

  test(
    'a genuinely unsupported voice post never falls back to another format',
    () async {
      peer.deny = 'NOT_MEMBER';
      await start('post');
      expect(peer.cursors, isEmpty);
      expect(devices, isEmpty);
      expect(state().queue, isEmpty);
      expect(peer.downloads, isEmpty);
    },
  );
  test(
    'a valid typed post enables context, changes to metadata disable it',
    () async {
      home.open(ChannelScope(null, _post));
      await start('post');
      expect(state().current?.isVoice, isTrue);
      expect(state().current?.channelId, 'feed');
      expect(state().canOpenSource, isTrue);
      expect(peer.cursors, isEmpty);
      var opened = 0;
      expect(
        await player.openSource(
          reveal: (t) {
            expect(t.channelId, 'feed');
            expect(t.dmId, isNull);
            opened++;
          },
        ),
        isTrue,
      );
      peer.rows['post']?['media'] = {'kind': 'voice_message', 'v': 99};
      expect(await player.openSource(reveal: (_) => opened++), isFalse);
      expect(opened, 1);
      expect(peer.cursors, isEmpty);
      expect(state().queue, isEmpty);
      await drained();
    },
  );

  test(
    'a private voice viewer preempts delayed completion of openSource',
    () async {
      await start('voice');
      peer.contextBarrier = Completer();
      final count = peer.contexts.length;
      var reveals = 0;
      final navigation = player.openSource(reveal: (_) => reveals++);
      await _until(() => peer.contexts.length > count);
      final owner = app.read(mediaPlaybackProvider.notifier);
      final bytes = Uint8List.fromList([1, 2, 3]);
      await owner.openSecureAttachment('private:sample', bytes, voice: true);
      peer.contextBarrier!.complete();
      expect(await navigation, isFalse);
      expect(reveals, 0);
      expect(state().canOpenSource, isFalse);
      await player.stop();
      expect(app.read(mediaPlaybackProvider).id, 'private:sample');
      await owner.stop();
      expect(bytes, [0, 0, 0]);
    },
    skip: !Platform.isWindows,
  );

  test('logout between file windows cancels and cannot install bytes after re-login', () async {
    peer.readBarrier = Completer();
    final playback = start('voice');
    await _until(() => peer.reads.length == 2);
    app.read(sessionProvider.notifier).set(null);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'me', nick: 'Me', token: ''));
    peer.readBarrier!.complete();
    await playback;
    await drained();
    expect(devices, isEmpty);
    expect(state().queue, isEmpty);
    expect(peer.cancelled, 1);
    await start('voice');
    expect(devices.single.opened, _digest);
    expect(peer.downloads, hasLength(2));
  });

  test(
    'privacy hint removes the affected DM even with local playback selected',
    () async {
      await player.playLocal(local);
      expect(player.enqueueIndex(_alpha, peer.entry('one')), isTrue);
      expect(player.enqueueIndex(_beta, peer.entry('three')), isTrue);
      peer.events.add({
        'type': 'social_changed',
        'privacy': true,
        'dm_id': 'a',
      });
      expect(state().queue.map((t) => t.messageId), ['', 'three']);
      expect(state().phase, MediaPlaybackPhase.playing);
      expect(devices.single.released, isFalse);
    },
  );
  test(
    'offline masks remote identities until revalidation and never auto resumes',
    () async {
      await start('one');
      await _until(() => state().queue.length == 3);
      devices.single.positions.add(const Duration(seconds: 2));
      peer.generation = 0;
      peer.updates.add(ConnStatus.offline);
      await _until(() => state().queue.isEmpty && devices.single.released);
      expect(player.enqueueIndex(_alpha, peer.entry('two')), isFalse);
      expect(await player.openSource(), isFalse);
      peer.rows.remove('two');
      peer.indexBarrier = Completer();
      final indexBefore = peer.cursors.length;
      peer.generation = 2;
      peer.updates.add(ConnStatus.connected);
      await _until(() => peer.cursors.length > indexBefore);
      expect(state().queue, isEmpty);
      peer.indexBarrier!.complete();
      await _until(() => state().current?.messageId == 'one');
      expect(state().queue.map((t) => t.messageId), ['older', 'one']);
      expect(state().phase, MediaPlaybackPhase.paused);
      expect(state().position.inSeconds, 2);
      expect(peer.downloads, hasLength(1));
      expect(devices, hasLength(1));
      await player.toggle();
      expect(state().phase, MediaPlaybackPhase.playing);
      expect(actions.sublist(actions.length - 3), ['load', 'seek', 'resume']);
      expect(state().position.inSeconds, 2);
    },
  );

  test('the mounted shell and login changes never create a decoder', () async {
    final visible = <bool>[];
    final observation = globalPlayerProvider.select((s) => s.current != null);
    final shell = app.listen(
      observation,
      (_, value) => visible.add(value),
      fireImmediately: true,
    );
    expect(visible, [false]);
    expect(devices, isEmpty);
    await player.playLocal(local);
    expect(visible, [false, true]);
    expect(player.enqueueIndex(_alpha, peer.entry('one')), isTrue);
    devices.single.positions.add(const Duration(milliseconds: 750));
    peer.generation = 0;
    peer.updates.add(ConnStatus.offline);
    await _until(() => state().queue.length == 1);
    expect(state().current?.isLocal, isTrue);
    expect(state().phase, MediaPlaybackPhase.playing);
    devices.single.positions.add(const Duration(milliseconds: 1250));
    expect(state().position.inMilliseconds, 1250);
    peer.generation = 2;
    peer.updates.add(ConnStatus.connected);
    await _until(() => state().queue.length == 2);
    expect(state().current?.isLocal, isTrue);
    expect(state().phase, MediaPlaybackPhase.playing);
    expect(state().position.inMilliseconds, 1250);
    expect(actions, ['load', 'resume']);
    expect(visible, [false, true]);
    shell.close();
    app.read(sessionProvider.notifier).set(null);
    await _until(() => devices.single.released);
    app
        .read(sessionProvider.notifier)
        .set(Session(userId: 'me', nick: 'Me', token: ''));
    final again = app.listen(
      observation,
      (_, value) => visible.add(value),
      fireImmediately: true,
    );
    await Future<void>.delayed(Duration.zero);
    expect(visible, [false, true, false]);
    expect(state().phase, MediaPlaybackPhase.idle);
    expect(state().queue, isEmpty);
    expect(devices, hasLength(1));
    expect(peer.downloads, isEmpty);
    again.close();
  });

  test(
    'logout and privacy invalidations cannot resurrect hidden references',
    () async {
      await start('one');
      peer.generation = 0;
      peer.updates.add(ConnStatus.offline);
      await _until(() => state().queue.isEmpty);
      peer.indexBarrier = Completer();
      final count = peer.cursors.length;
      peer.generation = 2;
      peer.updates.add(ConnStatus.connected);
      await _until(() => peer.cursors.length > count);
      app.read(sessionProvider.notifier).set(null);
      app
          .read(sessionProvider.notifier)
          .set(Session(userId: 'new', nick: 'new', token: ''));
      peer.indexBarrier!.complete();
      await Future<void>.delayed(Duration.zero);
      expect(state().queue, isEmpty);
      expect(devices, hasLength(1));
      await start('voice');
      peer.generation = 0;
      peer.updates.add(ConnStatus.offline);
      await _until(() => state().queue.isEmpty);
      peer.events.add({'type': 'dm_removed', 'dm_id': 'a'});
      peer.generation = 3;
      peer.updates.add(ConnStatus.connected);
      await Future<void>.delayed(Duration.zero);
      expect(state().queue, isEmpty);
      expect(devices, hasLength(2));
    },
  );
}
