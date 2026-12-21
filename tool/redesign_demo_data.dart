import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:grchat_client/src/chat/video_thumbnail.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

import 'package:grchat_client/src/settings/account_photo.dart';
import 'package:grchat_client/src/widgets/avatar.dart' show profileAvatars;

part 'demo_account.dart';
part 'demo_enrollment.dart';
part 'demo_files.dart';
part 'demo_messages.dart';
part 'demo_moments.dart';
part 'demo_social.dart';

typedef _Json = Map<String, dynamic>;

// Local demo data enters through the existing repository APIs. No socket,
// server configuration or user profile is used by this entry point.
class DemoConnection extends GrchatConnection {
  static const selfId = 'mira';
  static const selfName = 'Мира';
  static const _people = <_Json>[
    {'user_id': selfId, 'nick': selfName, 'role': 'owner', 'online': true},
    {'user_id': 'lena', 'nick': 'Лена', 'role': 'admin', 'online': true},
    {'user_id': 'anton', 'nick': 'Антон', 'role': 'member', 'online': true},
    {'user_id': 'sasha', 'nick': 'Саша', 'role': 'member', 'online': false},
  ];
  static const _standalone = <_Json>[
    {
      'channel_id': 'journal',
      'name': 'Полевой журнал',
      'type': 'broadcast',
      'alias': 'journal',
      'description':
          'Дневник экспедиции. Маршруты, фотографии и записи команды.',
      'role': 'owner',
      'subscribers_count': 48,
    },
  ];
  static const _studioChannels = <_Json>[
    {'channel_id': 'main', 'name': 'Лагерь', 'type': 'text'},
    {'channel_id': 'routes', 'name': 'Маршруты', 'type': 'text'},
    {'channel_id': 'materials', 'name': 'Материалы', 'type': 'text'},
    {'channel_id': 'voice', 'name': 'Костёр', 'type': 'voice'},
  ];
  static const _communities = <_Json>[
    {
      'community_id': 'field',
      'name': 'Экспедиция',
      'alias': 'field',
      'role': 'owner',
      'channels': _studioChannels,
    },
    {
      'community_id': 'lab',
      'name': 'Лаборатория',
      'alias': 'lab',
      'role': 'member',
      'channels': [
        {'channel_id': 'lab-chat', 'name': 'Разговоры', 'type': 'text'},
      ],
    },
  ];
  Iterable<_Json> _membersOf(Object? server) => switch (server) {
    'field' => _people.where((p) => p['user_id'] != 'sasha'),
    'lab' => _people,
    _ => [_people.first],
  };

  String get demoPassword => _demoEnrollment.password;
  final _demoEnrollment = _DemoEnrollmentState();
  final _demoAccount = _DemoAccountState();
  final _demoBlocked = <String>{};
  final _demoFiles = _DemoFileState();
  final _demoMessages = _DemoMessageState();
  _DemoMoments? _demoMoments;
  final _demoSocial = _DemoSocialState();
  var _events = StreamController<_Json>.broadcast();
  final _demoCommunities = <_Json>[];
  final _demoLayouts = <String, _Json>{};
  final _demoAvatars = <String, String>{};
  final _demoSetups = <String, _Json>{};
  final _reaction = <String, String>{};
  final _attachments = <String, _Json>{};
  final _files = <String, Uint8List>{};
  final _mime = <String, String>{};
  static const _chunkBytes = 24576;
  final _chunks = <String, BytesBuilder>{};
  final _schedule = <_Json>[];
  final _categories = <_Json>[
    {'category_id': 'work', 'name': 'Подготовка', 'position': 0},
    {'category_id': 'live', 'name': 'Голосовые комнаты', 'position': 1},
  ];
  final _placements = <_Json>[
    {'channel_id': 'main', 'position': 0},
    {'channel_id': 'routes', 'category_id': 'work', 'position': 0},
    {'channel_id': 'materials', 'category_id': 'work', 'position': 1},
    {'channel_id': 'voice', 'category_id': 'live', 'position': 0},
  ];
  final _roles = <_Json>[
    {
      'role_id': 'route-guide',
      'name': 'Куратор маршрута',
      'color': '#39755C',
      'member_ids': ['lena', 'anton'],
    },
    {
      'role_id': 'editor',
      'name': 'Редакция журнала',
      'color': '#A85D39',
      'member_ids': ['lena'],
    },
  ];
  final _direct = <_Json>[
    _dm('lena', [_people[0], _people[1]]),
    _dm('team', [_people[0], _people[2], _people[3]], group: true),
    _dm('sasha', [_people[0], _people[3]]),
  ];
  final _messages = <String, List<_Json>>{
    'main': [
      _message(
        'camp1',
        'lena',
        'Утром к 09:30 собираемся у входа в павильон. Я возьму запасные карты.',
        'main',
        9,
        5,
      ),
      _message(
        'camp2',
        'anton',
        '@Мира, проверил путь до озера. После причала спокойно можно идти по северной тропе.',
        'main',
        9,
        16,
      ),
      _message(
        'camp3',
        selfId,
        'Зафиксировала. В «Маршрутах» собираем всё, что понадобится на месте.',
        'main',
        9,
        24,
      ),
    ],
    'routes': [
      _message(
        'route1',
        'lena',
        'Первый отрезок вдоль воды. На развилке у берёз держимся левее.',
        'routes',
        9,
        2,
      ),
    ],
    'lab-chat': [
      _message(
        'lab1',
        'sasha',
        'Материалы разложены по папкам, можно приступать к сверке.',
        'lab-chat',
        11,
        6,
      ),
    ],
    'lena': [
      _message(
        'dm1',
        'lena',
        'Нашла старую карту берега. Смотри, тропа указана ещё до строительства причала.',
        'lena',
        10,
        4,
        direct: true,
      ),
      _message(
        'dm2',
        selfId,
        'Возьмём обе версии. На месте будет интересно сравнить.',
        'lena',
        10,
        12,
        direct: true,
      ),
      _message(
        'dm3',
        'lena',
        'Договорились. Встречаемся там же, у павильона.',
        'lena',
        10,
        16,
        direct: true,
      ),
    ],
    'team': [
      _message(
        'team1',
        'anton',
        'Всю аппаратуру сложил в один ящик. Зарядки лежат в боковом кармане.',
        'team',
        10,
        32,
        direct: true,
      ),
    ],
    'sasha': [
      _message(
        'sasha1',
        'sasha',
        'Сверим подписи к снимкам завтра?',
        'sasha',
        11,
        2,
        direct: true,
      ),
    ],
    'journal': [
      _message(
        'post1',
        selfId,
        'Северный берег\n\nТропа проходит вдоль воды и выходит к деревянному причалу. Возьмите карту на развилке. В обсуждении собираем детали для следующего выхода.',
        'journal',
        8,
        24,
        kind: 'post',
      ),
      _message(
        'post2',
        'lena',
        'Четверг · 09:30\n\nВстречаемся у входа в павильон. Маршрут начинается с короткого обхода старой станции.',
        'journal',
        10,
        2,
        kind: 'post',
      ),
    ],
  };
  final _comments = <String, List<_Json>>{
    'post1': [
      _comment(
        'comment1',
        'lena',
        'На старой карте есть ответвление ближе к воде. Сверим на месте?',
      ),
      _comment(
        'comment2',
        'anton',
        'Я возьму бумажную копию.',
        reply: 'comment1',
      ),
    ],
    'post2': [
      _comment('comment3', selfId, 'Если задерживаетесь, напишите в «Лагерь».'),
    ],
  };
  var _sequence = 0;
  final _pinned = <String>['post1'];

  @override
  bool get isOpen => !_events.isClosed;

  @override
  Future<void> connect(String host, int port) async {
    if (_events.isClosed) _events = StreamController<_Json>.broadcast();
    _resumeDemoFiles();
  }

  @override
  Stream<ConnStatus> get status => Stream.value(ConnStatus.connected);

  @override
  Stream<Map<String, dynamic>> get pushes => _events.stream;

  @override
  Future<void> dispose() async {
    _demoMoments?.dispose();
    _demoMoments = null;
    _demoFiles.dispose();
    if (!_events.isClosed) await _events.close();
    await super.dispose();
  }

  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    if (fields.containsKey('session_token') &&
        _demoAccount.hasLoggedIn &&
        (_demoAccount.token == null ||
            fields['session_token'] != _demoAccount.token)) {
      return {'type': 'error', 'code': 'NOT_AUTHENTICATED'};
    }
    if (const {
          'message_send',
          'message_forward',
          'message_react',
          'file_offer',
        }.contains(type) &&
        _blockedDirect(fields['dm_id'])) {
      return _denied;
    }
    final response =
        _enrollmentCommand(type, fields) ??
        _accountCommand(type, fields) ??
        _messageCommand(type, fields) ??
        _demoMoments?.command(type, fields) ??
        _socialCommand(type, fields) ??
        _fileCommand(type, fields);
    if (response != null) return response;
    final channel = fields['channel_id'] as String?;
    final dm = fields['dm_id'] as String?;
    final post = fields['post_id'] as String?;
    final key = channel ?? dm ?? '';
    final id = fields['message_id'] as String?;
    final messages = _messages[key] ?? const <_Json>[];
    switch (type) {
      case 'ping':
        return {
          if (_demoMoments != null) 'social_moments_v': 1,
          'type': 'pong',
          'account_v': 1,
          'account_profile_v': 2,
          'social_v': 1,
          'social_notifications_v': 1,
          'social_publications_v': 1,
          'content_search_v': 1,
          'message_reply_v': 1,
          'message_quote_v': 1,
          'message_reaction_v': 1,
          'message_forward_v': 1,
          'forward_privacy_v': 1,
          'saved_messages_v': 1,
          'forward_attribution_v': 1,
          'message_pins_v': 1,
          'read_state_v': 1,
          'first_unread_v': 1,
          'snapshot_sync_v': 1,
          'notifications_v': 1,
          'dm_metadata_v': 1,
          'file_recovery_v': 1,
          'file_transfer_v': 1,
          'file_window_v': 1,
          'multi_attachment_v': 1,
          'post_silent_files_v': 1,
          'schedule_silent_v': 1,
          'schedule_files_v': 1,
          'post_silent_v': 1,
          'post_pins_v': 1,
          'channel_posts_v': 1,
          'channel_post_tools_v': 1,
          'media_v': 1,
          'community_layout_v': 1,
          'community_roles_v': 1,
          'community_channel_acl_v': 1,
          'community_admin_v': 1,
          'broadcast_roles_v': 1,
          'community_setup_v': 1,
        };
      case 'list_my_communities':
        return {
          'communities': [..._communities, ..._demoCommunities],
        };
      case 'community_address_available':
        final alias = (fields['alias'] as String).trim();
        return {
          'type': 'community_address',
          'alias': alias,
          'available': _demoAddressFree(alias),
        };
      case 'create_community_setup':
        return _createDemoCommunity(fields);
      case 'community_avatar':
        final created = _demoAvatars[fields['community_id']];
        return created == null
            ? _missing
            : {'type': 'community_avatar', 'avatar_png': created};
      case 'list_my_channels':
        return {'channels': _standalone};
      case 'dm_pin':
        final id = fields['dm_id'] as String;
        if (!_direct.any((dm) => dm['dm_id'] == id)) return _missing;
        final pinned = fields['pinned'] as bool;
        if (pinned) {
          _demoMessages.pinnedDms.add(id);
        } else {
          _demoMessages.pinnedDms.remove(id);
        }
        _events.add({'type': 'dms_changed'});
        return {'type': 'dm_pinned', 'dm_id': id, 'pinned': pinned};
      case 'saved_open':
        return {
          'type': 'saved_opened',
          'dm_id': 'saved',
          'is_saved': true,
          'is_group': false,
          'members': [_people.first],
        };
      case 'dm_list':
        return {
          'dms': [
            for (final thread in _direct)
              {
                ...thread,
                'pinned': _demoMessages.pinnedDms.contains(thread['dm_id']),
                'muted':
                    _demoMessages.preferences['d:${thread['dm_id']}'] ?? false,
                if (_messages[thread['dm_id']]?.lastOrNull case final last?)
                  'last_message': {
                    ...last,
                    'id': last['message_id'],
                    'has_attachments':
                        (last['attachments'] as List?)?.isNotEmpty == true,
                  },
              },
          ],
        };
      case 'history':
        return {'messages': fields['before_id'] == null ? messages : <_Json>[]};
      case 'message_send':
      case 'post_send':
      case 'post_publish':
        final now = DateTime.now();
        final message = _message(
          _id('message'),
          selfId,
          fields['text'] as String? ?? '',
          key,
          now.hour,
          now.minute,
          direct: dm != null,
          kind: channel == 'journal' ? 'post' : 'text',
        )..['created_at'] = now.toUtc().toIso8601String();
        if (fields['silent'] == true) message['silent'] = true;
        (_messages[key] ??= []).add(message);
        _events.add({...message, 'type': 'message_new'});
        return {'type': 'message_sent', 'message_id': message['message_id']};
      case 'message_edit':
      case 'message_delete':
        for (final thread in _messages.values) {
          final index = thread.indexWhere(
            (message) => message['message_id'] == id,
          );
          if (index < 0) continue;
          if (type == 'message_delete') {
            final removed = thread.removeAt(index);
            _pinned.remove(id);
            _events.add({...removed, 'type': 'message_deleted'});
          } else {
            final edited = thread[index]
              ..['text'] = fields['text']
              ..['edited_at'] = DateTime.now().toUtc().toIso8601String();
            _events.add({...edited, 'type': 'message_edited'});
          }
          return _ok;
        }
        return _missing;
      case 'community_members':
        final query = (fields['query'] as String? ?? '').toLowerCase();
        final role = fields['role'];
        return {
          'members': [
            for (final person in _membersOf(fields['community_id']))
              if ((person['nick'] as String).toLowerCase().contains(query) &&
                  (role == null || role == person['role']))
                person,
          ],
        };
      case 'community_layout':
        return _demoLayouts[fields['community_id']] ??
            (fields['community_id'] == 'field'
                ? _layout
                : {
                    'can_manage': false,
                    'categories': <_Json>[],
                    'channels': [
                      {'channel_id': 'lab-chat', 'position': 0},
                    ],
                  });
      case 'community_category_save':
        final categoryId = fields['category_id'] as String? ?? _id('category');
        final entry = _categories
            .where((item) => item['category_id'] == categoryId)
            .firstOrNull;
        if (entry == null) {
          _categories.add({
            'category_id': categoryId,
            'name': fields['name'],
            'position': _categories.length,
          });
        } else {
          entry['name'] = fields['name'];
        }
        return _layout;
      case 'community_category_delete':
        _categories.removeWhere(
          (item) => item['category_id'] == fields['category_id'],
        );
        return _layout;
      case 'community_category_move':
      case 'community_channel_move':
        final field = type == 'community_category_move'
            ? 'category_id'
            : 'channel_id';
        final list = type == 'community_category_move'
            ? _categories
            : _placements;
        final item = list
            .where((item) => item[field] == fields[field])
            .firstOrNull;
        if (item != null) {
          if (field == 'channel_id') {
            item['category_id'] = fields['category_id'];
          }
          item['position'] = fields['position'] ?? item['position'];
        }
        return _layout;
      case 'community_roles':
        return _roleSnapshot;
      case 'community_role_save':
        final roleId = fields['role_id'] as String? ?? _id('role');
        final entry = _roles
            .where((item) => item['role_id'] == roleId)
            .firstOrNull;
        if (entry == null) {
          _roles.add({
            'role_id': roleId,
            'name': fields['name'],
            'color': fields['color'],
            'member_ids': <String>[],
          });
        } else {
          entry.addAll({'name': fields['name'], 'color': fields['color']});
        }
        return _roleSnapshot;
      case 'community_role_delete':
        _roles.removeWhere((item) => item['role_id'] == fields['role_id']);
        return _roleSnapshot;
      case 'community_role_assign':
        final entry = _roles
            .where((item) => item['role_id'] == fields['role_id'])
            .firstOrNull;
        if (entry != null) {
          final current = (entry['member_ids'] as List<String>).toSet();
          final user = fields['user_id'] as String;
          if (fields['assigned'] == false) {
            current.remove(user);
          } else {
            current.add(user);
          }
          entry['member_ids'] = current.toList();
        }
        return _roleSnapshot;
      case 'community_invites':
        return {'invites': <_Json>[]};
      case 'community_audit':
        return {'events': <_Json>[]};
      case 'community_channel_acl':
        return const {
          'read_level': 'inherit',
          'write_level': 'inherit',
          'can_manage': true,
          'can_write': true,
        };
      case 'voice_members':
        return {
          'members': [_people[1]],
          'user_limit': 8,
        };
      case 'presence':
        return {'users': _people};
      case 'find_user':
        return _people
                .where(
                  (person) =>
                      (person['nick'] as String).toLowerCase() ==
                      (fields['nick'] as String? ?? '').toLowerCase(),
                )
                .firstOrNull ??
            _missing;
      case 'find_channel':
        final hit = _standalone
            .where((item) => item['alias'] == fields['alias'])
            .firstOrNull;
        return hit == null
            ? _missing
            : {
                ...hit,
                'has_access': true,
                'is_subscribed': true,
                'my_role': hit['role'],
              };
      case 'find_server':
        final hit = _communities
            .where((item) => item['alias'] == fields['alias'])
            .firstOrNull;
        return hit == null
            ? _missing
            : {
                ...hit,
                'is_member': true,
                'members_count': _membersOf(hit['community_id']).length,
              };
      case 'dm_open':
        final person = _people
            .where((item) => item['nick'] == fields['nick'])
            .firstOrNull;
        if (person == null) return _missing;
        final peerId = person['user_id'] as String;
        if (!_direct.any((thread) => thread['dm_id'] == peerId)) {
          _direct.add(_dm(peerId, [_people.first, person]));
        }
        return {'type': 'dm_opened', 'dm_id': peerId};
      case 'post_state':
      case 'post_view':
        return _stats((fields['post_ids'] as List? ?? const []).cast<String>());
      case 'post_react':
        final reaction = fields['reaction'] as String?;
        if (post == null) return _missing;
        if (reaction == null) {
          _reaction.remove(post);
        } else {
          _reaction[post] = reaction;
        }
        return _stats([post]);
      case 'post_pin':
        final operation = fields['operation'];
        if (post != null &&
            !(_messages[key] ?? const <_Json>[]).any(
              (entry) => entry['message_id'] == post,
            )) {
          return _missing;
        }
        if (operation == null) _pinned.clear();
        _pinned.remove(post);
        if (operation != 'remove' && post != null) _pinned.insert(0, post);
        return _stats(post == null ? [] : [post]);
      case 'post_comments':
        return {'comments': _comments[post] ?? <_Json>[]};
      case 'post_comment_send':
        if (post == null) return _missing;
        final comment = _comment(
          _id('comment'),
          selfId,
          fields['text'] as String,
          reply: fields['reply_to'] as String?,
        );
        (_comments[post] ??= []).add(comment);
        return {'comment': comment};
      case 'post_comment_edit':
      case 'post_comment_delete':
        final comments = _comments[post];
        final index =
            comments?.indexWhere(
              (item) => item['comment_id'] == fields['comment_id'],
            ) ??
            -1;
        if (comments == null || index < 0) return _missing;
        if (type == 'post_comment_delete') {
          comments.removeAt(index);
          return _ok;
        }
        final edited = comments[index]
          ..['text'] = fields['text']
          ..['edited_at'] = DateTime.now().toUtc().toIso8601String();
        return {'comment': edited};
      case 'post_get':
        final message = messages
            .where((item) => item['message_id'] == post)
            .firstOrNull;
        return message == null ? _missing : {'post': message};
      case 'post_search':
        final query = (fields['query'] as String? ?? '').toLowerCase();
        return {
          'posts': messages
              .where(
                (item) =>
                    (item['text'] as String).toLowerCase().contains(query),
              )
              .toList(),
        };
      case 'storage_usage':
        return {'used_bytes': 120340, 'quota_bytes': 10485760};
      case 'typing':
      case 'presence_set':
      case 'missed_calls':
      case 'voice_join':
      case 'voice_leave':
        return _ok;
      default:
        return {'type': 'error', 'code': 'DEMO_UNAVAILABLE'};
    }
  }

  Future<void> seedMedia() async {
    const capturePath = String.fromEnvironment('GRCHAT_REDESIGN_DEMO_MEDIA');
    final fixture = capturePath.isEmpty
        ? Directory.fromUri(
            File(Platform.resolvedExecutable).parent.uri.resolve('demo-media/'),
          )
        : Directory(capturePath);
    final route = File.fromUri(fixture.uri.resolve('route.png'));
    final sketch = await route.exists()
        ? await route.readAsBytes()
        : (await rootBundle.load('assets/logo-icon.png')).buffer.asUint8List();
    if (await route.exists()) enableDemoMoments(image: sketch);
    _attach(
      _messages['lena']!.last,
      'sketch',
      'Карта маршрута.png',
      'image/png',
      sketch,
    );

    if (await route.exists()) {
      _attach(
        _messages['journal']!.last,
        'journal-route',
        'Северный маршрут.png',
        'image/png',
        sketch,
      );
    }
    final radio = File.fromUri(fixture.uri.resolve('radio.m4a'));
    final video = File.fromUri(fixture.uri.resolve('route.mp4'));
    final poster = File.fromUri(fixture.uri.resolve('route.jpg'));
    if (!await radio.exists() ||
        !await video.exists() ||
        !await poster.exists()) {
      return;
    }

    final voice = _message(
      'voice-demo',
      'anton',
      'Проверка радиосвязи',
      'materials',
      12,
      14,
    );
    final voiceBytes = await radio.readAsBytes();
    _attach(voice, 'voice-demo', 'Радиосвязь.m4a', 'audio/mp4', voiceBytes);
    voice['media'] = {
      'v': 1,
      'kind': 'voice_message',
      'duration_ms': 3000,
      'sha256': sha256.convert(voiceBytes).toString(),
      'waveform': [
        9,
        21,
        33,
        54,
        80,
        119,
        131,
        117,
        74,
        46,
        22,
        38,
        92,
        123,
        108,
        72,
        39,
        23,
        18,
      ],
    };

    final note = _message(
      'note-demo',
      'lena',
      'Участок у развилки',
      'materials',
      12,
      17,
    );
    final videoBytes = await video.readAsBytes();
    _attach(note, 'note-demo', 'Северный берег.mp4', 'video/mp4', videoBytes);
    note['media'] = {
      'v': 1,
      'kind': 'video_note',
      'duration_ms': 3000,
      'width': 256,
      'height': 256,
      'sha256': sha256.convert(videoBytes).toString(),
      'thumbnail_jpeg': base64Encode(await poster.readAsBytes()),
    };
    _messages['materials'] = [voice, note];
    if ((const bool.fromEnvironment('GRCHAT_ATLAS34') ||
            const bool.fromEnvironment('GRCHAT_ATLAS31_DEMO')) &&
        const String.fromEnvironment('GRCHAT_ATLAS34_STAGE') != 'initial') {
      final clip = _message('dm4', selfId, '', 'lena', 10, 18, direct: true);
      _attach(clip, 'scenic', 'У берега.mp4', 'video/mp4', videoBytes);
      final thumbnail = await boundedVideoThumbnail(video);
      if (thumbnail != null) {
        (clip['attachments'] as List<_Json>).single['thumbnail_jpeg'] =
            thumbnail;
      }
      _messages['lena']!.add(clip);
    }
  }

  void _attach(
    _Json message,
    String id,
    String filename,
    String mime,
    Uint8List bytes,
  ) {
    _files[id] = bytes;
    _mime[id] = mime;
    message['attachments'] = <_Json>[
      {
        'file_id': id,
        'filename': filename,
        'mime': mime,
        'size_bytes': bytes.length,
      },
    ];
  }

  void extendPublicationFixture() {
    final posts = _messages['journal']!;
    if (posts.length > 2) return;
    final route = _files['sketch'];
    final note = _messages['materials']?.lastOrNull;
    final video = _files['note-demo'];
    const observations = [
      'Контрольная точка отмечена на карте.',
      'Сверка оборудования\n\nВозьмите фонарь, запасную батарею и карту. '
          'Если связь пропадёт после развилки, группа встречается у пристани. '
          'Участок после моста проверим вместе утром.',
      'Карта участка и обход после дождя.',
      'Короткая запись у развилки.',
      'Фото маршрута.',
      'К протоколу добавили сведения о погоде. Ответьте в обсуждении, если '
          'для следующей поездки нужны дополнительные материалы.',
    ];
    for (var index = 0; index < 30; index++) {
      final id = 'atlas-post-$index';
      final variant = index % observations.length;
      final caption = '${index + 1}. ${observations[variant]}';
      final post = _message(
        id,
        index.isEven ? 'lena' : 'anton',
        caption,
        'journal',
        13,
        index,
        kind: 'post',
      );
      if ((variant == 2 || variant == 4) && route != null) {
        _attach(post, '$id-map', 'Карта.png', 'image/png', route);
      }
      if (variant == 3 && video != null && note?['media'] != null) {
        _attach(post, '$id-video', 'Развилка.mp4', 'video/mp4', video);
        post['media'] = note!['media'];
      }
      if (variant == 5) post['edited_at'] = post['created_at'];
      if (index.isEven) {
        _comments[id] = [
          _comment('$id-comment', 'lena', 'Внесла отметку в журнал.'),
        ];
      }
      posts.add(post);
    }
  }

  _Json get _layout => {
    'can_manage': true,
    'categories': _categories,
    'channels': _placements,
  };

  bool _demoAddressFree(String alias) =>
      ![..._communities, ..._demoCommunities].any(
        (community) =>
            (community['alias'] as String).toLowerCase() == alias.toLowerCase(),
      );

  _Json _createDemoCommunity(_Json fields) {
    final request = fields['setup_request_id'] as String;
    final previous = _demoSetups[request];
    if (previous != null) return previous;
    final alias = (fields['alias'] as String).trim();
    if (!_demoAddressFree(alias)) {
      return {'type': 'error', 'code': 'ALIAS_TAKEN'};
    }
    final id = _id('demo-community');
    final names = (fields['categories'] as List).cast<String>();
    final groups = [
      for (final (index, name) in names.indexed)
        {'category_id': _id('demo-category'), 'name': name, 'position': index},
    ];
    final rooms = <_Json>[];
    final positions = <_Json>[];
    for (final room in (fields['rooms'] as List).cast<_Json>()) {
      final channelId = _id('demo-channel');
      final categoryIndex = room['category'] as int;
      final category = categoryIndex < 0
          ? null
          : groups[categoryIndex]['category_id'];
      final position = positions
          .where((entry) => entry['category_id'] == category)
          .length;
      rooms.add({
        'channel_id': channelId,
        'name': room['name'],
        'type': room['type'],
      });
      positions.add({
        'channel_id': channelId,
        'category_id': category,
        'position': position,
      });
    }
    final avatar = fields['avatar_png'];
    if (avatar is String) _demoAvatars[id] = avatar;
    _demoLayouts[id] = {
      'can_manage': true,
      'categories': groups,
      'channels': positions,
    };
    _demoCommunities.add({
      'community_id': id,
      'name': fields['name'],
      'alias': alias,
      'description': fields['description'],
      'is_private': fields['is_private'],
      'role': 'owner',
      'can_manage': true,
      'can_moderate': true,
      'has_avatar': avatar is String,
      'channels': rooms,
    });
    return _demoSetups[request] = {
      'type': 'community_created',
      'community_id': id,
      'alias': alias,
    };
  }

  _Json get _roleSnapshot => {'can_manage': true, 'roles': _roles};

  _Json _stats(List<String> ids) => {
    'pinned_post_id': _pinned.firstOrNull,
    'post_pins_v': 1,
    'pinned_post_ids': [..._pinned],
    'posts': [
      for (final id in ids)
        {
          'post_id': id,
          'views': id == 'post1' ? 45 : 28,
          'comments': _comments[id]?.length ?? 0,
          'reactions': {
            'like': _reaction[id] == 'like' ? 8 : 7,
            if (_reaction[id] case final String reaction
                when reaction != 'like')
              reaction: 1,
          },
          'my_reaction': _reaction[id],
        },
    ],
  };

  bool _blockedDirect(Object? dm) =>
      dm != null &&
      _direct.any(
        (thread) =>
            thread['dm_id'] == dm &&
            thread['is_group'] == false &&
            (thread['members'] as List).any(
              (m) => _demoBlocked.contains(m['user_id']),
            ),
      );

  static const _denied = {'type': 'error', 'code': 'NO_PERMISSION'};
  static const _ok = {'type': 'ok'};
  static const _missing = {'type': 'error', 'code': 'NOT_FOUND'};
  String _id(String prefix) => '$prefix-${++_sequence}';
}

_Json _dm(String id, List<_Json> members, {bool group = false}) => {
  'dm_id': id,
  'members': members,
  'is_group': group,
};

_Json _author(String id) =>
    DemoConnection._people.firstWhere((person) => person['user_id'] == id);

_Json _message(
  String id,
  String author,
  String text,
  String scope,
  int hour,
  int minute, {
  bool direct = false,
  String kind = 'text',
}) => {
  'message_id': id,
  'author_id': author,
  'author_nick': _author(author)['nick'],
  'text': text,
  direct ? 'dm_id' : 'channel_id': scope,
  'kind': kind,
  'created_at': DateTime.utc(2026, 12, 8, hour, minute).toIso8601String(),
};

_Json _comment(String id, String author, String text, {String? reply}) => {
  'comment_id': id,
  'author_id': author,
  'author_nick': _author(author)['nick'],
  'text': text,
  'created_at': '2026-12-08T11:11:00Z',
  'reply_to': reply,
};
