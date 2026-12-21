import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:grchat_client/src/chat/pending_publication.dart';

void main() {
  test(
    'retry restores the same schedule ID and UTC time after a lost reply',
    () async {
      SharedPreferences.setMockInitialValues({});
      final attempts = <(String, DateTime)>[];
      final date = DateTime.utc(2027, 1, 1, 11, 0);
      var selections = 0;
      var acknowledged = false;

      Future<bool> submit() => sendPendingPublication(
        account: 'fixture|author',
        channelId: 'news',
        text: 'Publication',
        chooseTime: () async {
          selections++;
          return date;
        },
        send: (id, when) async {
          attempts.add((id, when));
          if (!acknowledged) throw StateError('Fixture simulated a lost reply');
        },
      );

      await expectLater(submit(), throwsStateError);
      acknowledged = true;
      expect(await submit(), isTrue);
      expect(attempts, hasLength(2));
      expect(attempts[0], attempts[1]);
      expect(attempts[1].$2, date);
      expect(selections, 1);

      expect(await submit(), isTrue);
      expect(attempts[2].$1, isNot(attempts[1].$1));
      expect(selections, 2);
    },
  );
}
