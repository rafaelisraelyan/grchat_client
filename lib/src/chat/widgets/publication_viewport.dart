import 'package:flutter/material.dart';

import '../feed_density.dart';

/// One lazy list for both presentations. The slivers before and after the
/// reading position grow away from the same post, even when their extents
/// change. No off-screen size estimates or walks through earlier pages.
class PublicationViewport extends StatefulWidget {
  const PublicationViewport({
    super.key,
    required this.ids,
    required this.density,
    required this.buildPost,
    required this.header,
    required this.footer,
    this.onMore,
  });

  final List<String> ids;
  final FeedDensity density;
  final Widget Function(BuildContext, String) buildPost;
  final Widget header, footer;
  final VoidCallback? onMore;

  @override
  State<PublicationViewport> createState() => _PublicationViewportState();
}

class _PublicationViewportState extends State<PublicationViewport> {
  final _viewport = GlobalKey();
  final _rows = <String, GlobalKey>{};
  var _scroll = ScrollController(keepScrollOffset: false);
  String? _center;
  double _anchor = 0;
  int _revision = 0;

  @override
  void didUpdateWidget(PublicationViewport oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.ids, oldWidget.ids)) {
      final present = widget.ids.toSet();
      _rows.removeWhere((key, _) => !present.contains(key));
    }
    if (widget.density != oldWidget.density ||
        (_center != null && !widget.ids.contains(_center))) {
      _remember();
    }
  }

  void _remember() {
    // At the top, keep the header at the top even if the next frame changes
    // window height, text size or the number of lines in the header.
    if (_center == null &&
        _scroll.hasClients &&
        _scroll.position.extentBefore <= .01) {
      return;
    }
    final viewport = _viewport.currentContext?.findRenderObject();
    double? first;
    String? center;
    double height = 0;
    if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
      height = viewport.size.height;
      for (final entry in _rows.entries) {
        final row = entry.value.currentContext?.findRenderObject();
        if (row is! RenderBox || !row.attached || !row.hasSize) continue;
        final y = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
        if (!y.isFinite || y >= height || y + row.size.height <= 0) continue;
        if (first == null || y < first) {
          center = entry.key;
          first = y;
        }
      }
    }
    _center = center;
    _anchor = first != null && first > 0 && height > 0
        ? (first / height).clamp(0, 1)
        : 0;
    // A tall expanded post may be cropped well past its new compact height.
    // Retain small offsets exactly and keep at least its final line visible.
    final previous = _scroll;
    _scroll = ScrollController(
      keepScrollOffset: false,
      initialScrollOffset: first == null ? 0 : (-first).clamp(0.0, 56.0),
    );
    _revision++;
    WidgetsBinding.instance.addPostFrameCallback((_) => previous.dispose());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ids = widget.ids;
    final start = _center == null ? 0 : ids.indexOf(_center!);
    const pivot = ValueKey('social.pivot');
    Widget post(BuildContext context, int index) {
      final id = ids[index];
      return KeyedSubtree(
        key: _rows.putIfAbsent(id, () => GlobalKey()),
        child: widget.buildPost(context, id),
      );
    }

    return SizedBox.expand(
      key: _viewport,
      child: NotificationListener<ScrollNotification>(
        onNotification: (event) {
          if (event.depth == 0 &&
              event.metrics.axis == Axis.vertical &&
              event is ScrollUpdateNotification &&
              event.metrics.extentAfter < 320 &&
              event.scrollDelta != null &&
              event.scrollDelta! > 0) {
            widget.onMore?.call();
          }
          return false;
        },
        child: CustomScrollView(
          key: ValueKey(_revision),
          controller: _scroll,
          center: _center == null ? null : pivot,
          anchor: _anchor,
          slivers: [
            SliverToBoxAdapter(child: widget.header),
            if (start > 0)
              SliverList.builder(
                itemCount: start,
                itemBuilder: (context, index) =>
                    post(context, start - index - 1),
              ),
            SliverList.builder(
              key: pivot,
              itemCount: ids.length - start,
              itemBuilder: (context, index) => post(context, start + index),
            ),
            SliverToBoxAdapter(child: widget.footer),
          ],
        ),
      ),
    );
  }
}
