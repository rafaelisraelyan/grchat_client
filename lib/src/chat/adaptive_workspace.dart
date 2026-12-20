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

  static const railWidth = 76.0;
  static const expandedRailWidth = 84.0;
  static const frameInset = 10.0;
  static const preferredSidebar = 370.0;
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
  double get gap => rail ? 10 : 0;
  double get inset => rail ? frameInset : 0;

  factory AdaptiveWorkspaceLayout.resolve({
    required double width,
    required double textScale,
    required bool publication,
    required bool detailsRequested,
    AdaptiveWorkspaceLayout? previous,
  }) {
    final extra = ((textScale - 1).clamp(0.0, 1.0) * 112).toDouble();
    final reading = (width < 1024 ? 460.0 : 560.0) + extra * 1.35;
    final compactWidth = scaledRailWidth(false, textScale);
    final expandedWidth = scaledRailWidth(true, textScale);
    final mode = width < reading + compactWidth + 40 + 240 && width >= 1024
        ? WorkspaceRail.hidden
        : width >= 1211
        ? WorkspaceRail.expanded
        : width >= 1024
        ? WorkspaceRail.compact
        : WorkspaceRail.hidden;
    final rail = switch (mode) {
      WorkspaceRail.expanded => expandedWidth,
      WorkspaceRail.compact => compactWidth,
      _ => 0.0,
    };
    final inner = width - rail - (rail > 0 ? 40 : 0);
    final sidebarBudget = (inner - reading).clamp(0.0, preferredSidebar);
    final target = width >= 1211
        ? (width * .254).roundToDouble().clamp(300.0, preferredSidebar)
        : 305.0;
    final tablet = rail == 0 && width >= 768 && sidebarBudget >= 277;
    final sidebar = tablet
        ? (width * .36).clamp(277.0, sidebarBudget.clamp(277.0, 320.0))
        : rail > 0
        ? target.clamp(0.0, sidebarBudget)
        : 0.0;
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
    final minimumFeed = 480.0 + extra;
    final minimumThread = 352.0 + extra / 2;
    final threshold =
        minimumFeed + minimumThread + (wasDocked ? 0 : _entryMargin);
    if (width < threshold) return width;
    final preferred = (width * .28).clamp(minimumThread, 390.0 + extra / 2);
    return preferred.clamp(minimumThread, width - minimumFeed);
  }
}
