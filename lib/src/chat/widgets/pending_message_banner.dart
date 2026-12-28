import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../../widgets/esc_pop.dart';
import '../pending_operations.dart';

typedef PendingMessageAction = ({PendingOperation item, bool retry});

class PendingMessageBanner extends StatelessWidget {
  const PendingMessageBanner({
    super.key,
    required this.count,
    required this.onOpen,
  });

  final int count;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => GrchatSurface(
    key: const ValueKey('pending.summary'),
    depth: GrchatDepth.composer,
    color: GrchatColors.of(context).surfaceElevated,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Row(
        children: [
          const Icon(Icons.schedule_outlined, size: 18),
          const SizedBox(width: 8),
          Expanded(child: Text('Незавершённые отправки · $count')),
          TextButton(
            key: const ValueKey('pending.manage'),
            style: TextButton.styleFrom(
              minimumSize: const Size(44, 36),
              visualDensity: VisualDensity.standard,
              tapTargetSize: MaterialTapTargetSize.padded,
            ),
            onPressed: onOpen,
            child: const Text('Открыть'),
          ),
        ],
      ),
    ),
  );
}

Future<PendingMessageAction?> showPendingMessages(
  BuildContext context,
  List<PendingOperation> items,
  bool Function(PendingOperation) canRetry,
) => showEscDialog(
  context: context,
  builder: (context) => AlertDialog(
    key: const ValueKey('pending.dialog'),
    title: const Text('Незавершённые отправки'),
    content: SizedBox(
      width: 440,
      height: (items.length * 116 * MediaQuery.textScalerOf(context).scale(1))
          .clamp(116, (MediaQuery.sizeOf(context).height * .45).clamp(116, 420))
          .toDouble(),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: items.length,
        separatorBuilder: (context, index) => const Divider(),
        itemBuilder: (context, index) {
          final item = items[index];
          final date = item.since.toLocal();
          String two(int number) => number.toString().padLeft(2, '0');
          final shortDate = '${two(date.day)}.${two(date.month)}.${date.year}';
          final time = '${two(date.hour)}:${two(date.minute)}';
          final type = switch (item.kind) {
            'forward' => 'Пересылка',
            'reply' => 'Ответ',
            _ => 'Сообщение',
          };
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$type · $shortDate, $time'),
              Text(
                canRetry(item)
                    ? 'Сервер мог уже принять отправку. Повтор использует ту же операцию.'
                    : 'Проверьте историю. Для повтора выполните то же действие с исходным текстом или сообщением.',
              ),
              OverflowBar(
                children: [
                  TextButton(
                    onPressed: () =>
                        Navigator.pop(context, (item: item, retry: false)),
                    child: const Text('Забыть запись'),
                  ),
                  if (canRetry(item))
                    FilledButton.tonal(
                      key: const ValueKey('pending.retry'),
                      onPressed: () =>
                          Navigator.pop(context, (item: item, retry: true)),
                      child: const Text('Повторить отправку'),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Закрыть'),
      ),
    ],
  ),
);

Future<bool> confirmForgetPendingMessage(BuildContext context) async =>
    await showEscDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Забыть локальную запись?'),
        content: const Text(
          'Если сервер уже принял сообщение, оно останется в истории. Такая же отправка после удаления записи станет новой операцией. Проверьте историю перед отправкой.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Назад'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Забыть запись'),
          ),
        ],
      ),
    ) ??
    false;
