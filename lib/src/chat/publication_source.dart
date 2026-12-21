import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';
import 'discovery_repository.dart';
import 'forward_access.dart';
import 'home_state.dart';
import 'models.dart';
import 'post_repository.dart';

/// A feed card does not own the active chat. Re-read its exact source before
/// the user chooses a destination, then revoke the reference on changes.
final class PublicationSource {
  PublicationSource._(this.post, this._current);
  final Message post;
  final bool Function() _current;
  final _alive = ValueNotifier(true);
  late final StreamSubscription<Map<String, dynamic>> _events;
  ValueListenable<bool> get alive => _alive;
  bool get valid => _alive.value && _current();

  static Future<PublicationSource?> verify(
    WidgetRef ref,
    Message presented,
  ) async {
    final connection = ref.read(connectionProvider);
    final generation = connection.socketGeneration;
    final session = ref.read(sessionProvider);
    final access = ref.read(forwardAccessProvider);
    final channel = presented.channelId;
    if (session == null ||
        !presented.isPost ||
        channel == null ||
        presented.dmId != null) {
      return null;
    }
    bool current() =>
        ref.context.mounted &&
        identical(ref.read(sessionProvider), session) &&
        identical(ref.read(connectionProvider), connection) &&
        connection.socketGeneration == generation &&
        ref.read(forwardAccessProvider) == access &&
        ref.read(homeStateProvider).myChannels.any((c) => c.id == channel);
    if (!current()) return null;
    final source = PublicationSource._(presented, current);
    source._events = connection.pushes.listen((e) {
      if (discoveryAccessChanged(e) ||
          (e['message_id'] == presented.id &&
              (e['type'] == 'message_deleted' ||
                  e['type'] == 'message_edited'))) {
        source._alive.value = false;
      }
    });
    try {
      final fresh = await ref
          .read(postRepositoryProvider)
          .getPost(channel, presented.id);
      if (source.valid &&
          fresh.isPost &&
          fresh.dmId == null &&
          fresh.id == presented.id &&
          fresh.channelId == channel &&
          fresh.authorId == presented.authorId &&
          fresh.text == presented.text &&
          fresh.editedAt == presented.editedAt &&
          listEquals(
            fresh.attachments.map((a) => a.fileId).toList(),
            presented.attachments.map((a) => a.fileId).toList(),
          )) {
        return source;
      }
    } catch (_) {
      source.close();
      rethrow;
    }
    source.close();
    return null;
  }

  void close() {
    _alive.value = false;
    unawaited(_events.cancel());
    _alive.dispose();
  }
}
