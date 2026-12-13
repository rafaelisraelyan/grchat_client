enum WorkspaceRail { hidden, compact, expanded }

/// Widths in logical pixels for the navigation, conversation and inspector.
/// Entry uses spare space beyond the safe minimum to keep docks from flickering.
class AdaptiveWorkspaceLayout {
  const AdaptiveWorkspaceLayout._({
    required this.railMode,
    required this.railExtent,
    required this.sidebar,
    required this.dockDetails,
    required this.canDockDetails,
    required this.readingMinimum,
    required this.sidebarBudget,
  });

  static const railWidth = 68.0;
  static const expandedRailWidth = 88.0;
  static const frameInset = 8.0;
  static const preferredSidebar = 246.0;
  static const minimumSidebar = 190.0;
  static const detailsWidth = 230.0;
  static const _entryMargin = 24.0;

  final WorkspaceRail railMode;
  final double railExtent;
  static double scaledRailWidth(bool expanded, double scale) =>
      (expanded ? expandedRailWidth : railWidth) +
      (scale - 1).clamp(0.0, 1.0) * 62;

  final double sidebar;
  final bool dockDetails;
  final bool canDockDetails;
  final double readingMinimum;
  final double sidebarBudget;

  bool get hasSidebar => sidebar > 0;
  bool get rail => railMode != WorkspaceRail.hidden;
  double get gap => railMode == WorkspaceRail.expanded
      ? 8
      : rail
      ? 4
      : 0;
  double get inset => rail ? frameInset : 0;

  factory AdaptiveWorkspaceLayout.resolve({
    required double width,
    required double textScale,
    required bool publication,
    required bool detailsRequested,
    AdaptiveWorkspaceLayout? previous,
  }) {
    final extra = ((textScale - 1).clamp(0.0, 1.0) * 112).toDouble();
    final reading = 600.0 + extra;
    final compactWidth = scaledRailWidth(false, textScale);
    final expandedWidth = scaledRailWidth(true, textScale);
    final sidebarMinimum = minimumSidebar;
    final entryMargin = previous?.rail == true ? 0.0 : _entryMargin;
    final compactMinimum =
        reading + sidebarMinimum + compactWidth + 2 * frameInset;
    final wideMinimum =
        reading +
        (preferredSidebar + (publication ? 0 : detailsWidth)) +
        expandedWidth +
        2 * frameInset;
    final fitsExpanded =
        width >=
        wideMinimum +
            (previous?.railMode == WorkspaceRail.expanded ? 0 : _entryMargin);
    final mode = fitsExpanded
        ? WorkspaceRail.expanded
        : width >= compactMinimum + entryMargin
        ? WorkspaceRail.compact
        : WorkspaceRail.hidden;
    final inner = switch (mode) {
      WorkspaceRail.hidden => width,
      WorkspaceRail.compact => width - compactWidth - 2 * frameInset,
      WorkspaceRail.expanded => width - expandedWidth - 2 * frameInset,
    };
    final sidebarBudget = (inner - reading).clamp(0.0, preferredSidebar);
    final sidebar = mode != WorkspaceRail.hidden ? sidebarBudget : 0.0;
    final canDockDetails =
        !publication &&
        inner - sidebar >=
            reading +
                detailsWidth +
                ((previous?.canDockDetails ?? false) ? 0 : _entryMargin);
    return AdaptiveWorkspaceLayout._(
      railMode: mode,
      railExtent: mode == WorkspaceRail.hidden
          ? 0
          : mode == WorkspaceRail.expanded
          ? expandedWidth
          : compactWidth,
      sidebar: sidebar,
      dockDetails: detailsRequested && canDockDetails,
      canDockDetails: canDockDetails,
      readingMinimum: reading,
      sidebarBudget: sidebarBudget,
    );
  }

  /// A discussion joins the feed only when both columns can remain readable.
  static double discussionWidth({
    required double width,
    required double textScale,
    required bool wasDocked,
  }) {
    final extra = ((textScale - 1).clamp(0.0, 1.0) * 80).toDouble();
    final minimumFeed = 460.0 + extra;
    final minimumThread = 330.0 + extra / 2;
    final threshold =
        minimumFeed + minimumThread + (wasDocked ? 0 : _entryMargin);
    if (width < threshold) return width;
    final preferred = (width * .28).clamp(minimumThread, 390.0 + extra / 2);
    return preferred.clamp(minimumThread, width - minimumFeed);
  }
}
