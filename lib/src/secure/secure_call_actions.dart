import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../call/call_state.dart';
import 'secure_call.dart';
import 'secure_call_hub.dart';
import 'secure_dm.dart';

/// The workspace hub owns routing. Standalone test screens have no hub and
/// keep their original, screen-local, fail-closed subscription.
class SecureCallActions extends ConsumerStatefulWidget {
  const SecureCallActions({
    super.key,
    this.hub,
    required this.dm,
    required this.peerLabel,
    required this.incoming,
    required this.send,
  });

  final SecureCallHub? hub;
  final SecureDm dm;
  final String? peerLabel;
  final Stream<Map<String, dynamic>> incoming;
  final Future<void> Function(Map<String, dynamic>) send;

  @override
  ConsumerState<SecureCallActions> createState() => _SecureCallActionsState();
}

class _SecureCallActionsState extends ConsumerState<SecureCallActions> {
  late final CallState _calls;
  late SecureCallBinding _binding;
  late StreamSubscription<Map<String, dynamic>> _events;
  Timer? _timer;
  bool _checking = false;
  final _seen = <String>{};

  @override
  void initState() {
    super.initState();
    _calls = ref.read(callStateProvider.notifier);
    if (widget.hub == null) _attach();
  }

  @override
  void didUpdateWidget(SecureCallActions oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hub != null) return;
    if (widget.dm != oldWidget.dm || !_binding.trusted) {
      _detach();
      _attach();
    }
  }

  void _attach() {
    final link = _binding = SecureCallBinding(
      widget.dm,
      widget.send,
      widget.peerLabel ?? 'Собеседник',
    );
    _events = widget.incoming.listen(
      (data) {
        final signal = link.receive(data);
        if (signal == null || !_seen.add('${signal.id}/${signal.kind}')) return;
        if (_seen.length > 128) _seen.remove(_seen.first);
        unawaited(_calls.receiveSecure(link, signal));
      },
      onError: (Object _) => unawaited(_calls.leaveSecure(link, failed: true)),
      onDone: () => unawaited(_calls.leaveSecure(link, failed: true)),
    );
    _timer = Timer.periodic(const Duration(seconds: 3), (_) async {
      if (_checking || !_calls.ownsSecure(link)) return;
      _checking = true;
      try {
        await link.dm.sync().timeout(const Duration(seconds: 10));
        if (!link.trusted) await _calls.leaveSecure(link, failed: true);
      } catch (_) {
        await _calls.leaveSecure(link, failed: true);
      } finally {
        _checking = false;
      }
    });
  }

  void _detach() {
    final link = _binding;
    link.closed = true;
    _timer?.cancel();
    unawaited(_events.cancel());
    // Riverpod must not publish provider changes during widget disposal.
    scheduleMicrotask(() => unawaited(_calls.leaveSecure(link)));
  }

  @override
  void dispose() {
    if (widget.hub == null) _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<bool>(
    key: const ValueKey('secure.call'),
    enabled: ref.watch(callStateProvider.select((value) => value == null)),
    tooltip: 'Защищённый звонок',
    icon: const Icon(Icons.add_call),
    onSelected: (video) {
      if (!mounted) return;
      final hub = widget.hub;
      final link = hub == null ? _binding : hub.binding(widget.dm);
      if (link != null) unawaited(_calls.startSecure(link, video: video));
    },
    itemBuilder: (_) => const [
      PopupMenuItem(value: false, child: Text('Защищённый аудиозвонок')),
      PopupMenuItem(value: true, child: Text('Защищённый видеозвонок')),
    ],
  );
}
