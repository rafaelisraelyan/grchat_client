import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/providers.dart';

/// Session-only preferences. Never use these identifiers as authorization:
/// apply ordering only after resolving and filtering current destinations.
final forwardPinsProvider = NotifierProvider<ForwardPins, List<String>>(
  ForwardPins.new,
);

class ForwardPins extends Notifier<List<String>> {
  @override
  List<String> build() {
    ref.watch(sessionProvider);
    ref.watch(connectionProvider);
    return const [];
  }

  void toggle(String key) {
    if (key.isEmpty || key == 'saved') return;
    state = List.unmodifiable(
      state.contains(key) ? state.where((id) => id != key) : [key, ...state],
    );
  }

  void replaceContact(String contact, String destination) {
    if (!state.contains(contact)) return;
    state = List.unmodifiable({
      for (final id in state) id == contact ? destination : id,
    });
  }
}
