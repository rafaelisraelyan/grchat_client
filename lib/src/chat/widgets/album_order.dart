import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../widgets/esc_pop.dart';
import '../home_state.dart';

typedef AlbumEntry = ({String name, String? path});

/// Return original indices, so equal file names never alias one another.
/// Drop the route when the account or the active conversation is replaced.
Future<List<int>?> showAlbumOrder(
  BuildContext context,
  List<AlbumEntry> files, {
  required String confirm,
}) {
  final container = ProviderScope.containerOf(context, listen: false);
  final session = container.read(sessionProvider);
  final connection = container.read(connectionProvider);
  final scope = container.read(homeStateProvider).scope?.key;
  return showEscDialog<List<int>>(
    context: context,
    builder: (_) => UncontrolledProviderScope(
      container: container,
      child: Consumer(
        builder: (context, ref, _) {
          final active =
              identical(ref.watch(sessionProvider), session) &&
              identical(ref.watch(connectionProvider), connection) &&
              ref.watch(homeStateProvider.select((h) => h.scope?.key)) == scope;
          if (!active) {
            final route = ModalRoute.of(context);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (route != null && route.isActive) {
                route.navigator?.removeRoute(route);
              }
            });
            return const SizedBox.shrink();
          }
          return AlbumOrderDialog(files: files, confirm: confirm);
        },
      ),
    ),
  );
}

class AlbumOrderDialog extends StatefulWidget {
  const AlbumOrderDialog({
    super.key,
    required this.files,
    required this.confirm,
  });
  final List<AlbumEntry> files;
  final String confirm;

  @override
  State<AlbumOrderDialog> createState() => _AlbumOrderDialogState();
}

// FileImage normally keys the global cache by path and scale. The picker
// can return a different image at the same path on the next invocation.
class _SelectionImage extends FileImage {
  const _SelectionImage(super.file);

  @override
  bool operator ==(Object other) => identical(this, other);

  @override
  int get hashCode => identityHashCode(this);
}

class _AlbumOrderDialogState extends State<AlbumOrderDialog> {
  late final _order = List.generate(widget.files.length, (i) => i);
  final _previews = <String, ImageProvider>{};

  @override
  void dispose() {
    for (final preview in _previews.values) {
      unawaited(preview.evict());
    }
    super.dispose();
  }

  void _move(int from, int to) {
    if (from == to) return;
    setState(() => _order.insert(to, _order.removeAt(from)));
  }

  Widget _preview(AlbumEntry file) {
    const fallback = Icon(Icons.insert_drive_file_outlined);
    final path = file.path;
    if (kIsWeb ||
        path == null ||
        !RegExp(
          r'\.(png|jpe?g|webp|gif)$',
          caseSensitive: false,
        ).hasMatch(file.name)) {
      return fallback;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image(
        image: _previews.putIfAbsent(
          path,
          () => ResizeImage(_SelectionImage(File(path)), width: 112),
        ),
        fit: BoxFit.cover,
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) => fallback,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return Dialog(
      backgroundColor: colors.surfaceElevated,
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Порядок вложений',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ReorderableListView.builder(
                  shrinkWrap: true,
                  buildDefaultDragHandles: false,
                  itemCount: _order.length,
                  onReorderItem: _move,
                  itemBuilder: (context, index) {
                    final id = _order[index];
                    final file = widget.files[id];
                    return Padding(
                      key: ValueKey('album.row.$id'),
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: index,
                            child: MouseRegion(
                              cursor: SystemMouseCursors.grab,
                              child: Tooltip(
                                message: 'Перетащить',
                                child: Row(
                                  children: [
                                    Icon(
                                      Icons.drag_indicator,
                                      color: colors.textMuted,
                                      size: 20,
                                    ),
                                    SizedBox.square(
                                      dimension: 44,
                                      child: _preview(file),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Tooltip(
                              message: file.name,
                              child: Text(
                                '${index + 1}. ${file.name}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          for (final step in [-1, 1])
                            IconButton(
                              key: ValueKey('album.move.$id.$step'),
                              style: IconButton.styleFrom(
                                minimumSize: const Size.square(44),
                              ),
                              tooltip: step < 0
                                  ? 'Переместить выше'
                                  : 'Переместить ниже',
                              icon: Icon(
                                step < 0
                                    ? Icons.arrow_upward
                                    : Icons.arrow_downward,
                                size: 18,
                              ),
                              onPressed:
                                  index + step < 0 ||
                                      index + step >= _order.length
                                  ? null
                                  : () => _move(index, index + step),
                            ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    style: TextButton.styleFrom(
                      minimumSize: const Size(64, 44),
                      visualDensity: VisualDensity.standard,
                    ),
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Отмена'),
                  ),
                  FilledButton(
                    key: const ValueKey('album.apply'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(64, 44),
                      visualDensity: VisualDensity.standard,
                    ),
                    onPressed: () =>
                        Navigator.pop(context, List<int>.unmodifiable(_order)),
                    child: Text(widget.confirm),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
