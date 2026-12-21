import 'package:shared_preferences/shared_preferences.dart';

/// Keep synthetic receipts in the test isolate. Never open a user's store.
void resetFixturePreferences() => SharedPreferences.setMockInitialValues({});
