import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/chat/home_state.dart';
import 'package:grchat_client/src/chat/models.dart';
import 'package:grchat_client/src/chat/widgets/message_list.dart';

void main() {
  test('a cache row or a clipped end never advances the reading cursor', () {
    expect(visibleMessageEnd(500, 60, 480), isFalse);
    expect(visibleMessageEnd(470, 60, 480), isFalse);
    expect(visibleMessageEnd(-55, 60, 480), isFalse);
    expect(visibleMessageEnd(160, 60, 480), isTrue);
    expect(visibleMessageEnd(-320, 800, 480), isTrue);
    expect(visibleMessageEnd(0, 800, 480), isFalse);
  });
  test('signed pushes between history and roster survive once in order', () {
    Message msg(String id, String text) => Message(
      id: id,
      authorId: 'a',
      authorNick: 'A',
      text: text,
      createdAt: '2026-01-01T10:00:00Z',
    );
    final page = mergeHistoryPage(
      [msg('a', '1'), msg('b', 'updated')],
      [msg('b', '2'), msg('c', '3'), msg('c', '3')],
    );
    expect(page.map((m) => m.text), ['1', 'updated', '3']);
  });
}
