import 'package:material_ui/material_ui.dart';

import '../ui/widgets/detail_pane.dart';
import '../ui/widgets/status_bar_scrim.dart';

/// The frame of a tab's page, as the layout's `<main>` set it: at most
/// 600 wide and centred, 16 from the sides, clear of the status bar at the
/// top and of the floating tab bar at the bottom.
class ShellPage extends StatelessWidget {
  const ShellPage({super.key, required List<Widget> this.children, this.controller}) : slivers = null;

  /// The same frame around [slivers], for a page long enough to build its rows only as they come into view.
  const ShellPage.slivers({super.key, required List<Widget> this.slivers, this.controller}) : children = null;

  final List<Widget>? children;
  final List<Widget>? slivers;
  final ScrollController? controller;

  /// Room for the floating tab bar under the last item.
  static const bottomClearance = 132.0;

  static const maxWidth = 600.0;

  /// The page's padding, for pages that build their own scroll view.
  static EdgeInsets padding(BuildContext context) {
    final safe = MediaQuery.paddingOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final side = width > maxWidth + 32 ? (width - maxWidth) / 2 : 16.0;
    // The wide layout has no floating tab bar over the page's end
    final bottom = WideLayout.of(context) ? 32.0 : bottomClearance;
    return EdgeInsets.fromLTRB(side, safe.top + 16, side, safe.bottom + bottom);
  }

  @override
  Widget build(BuildContext context) {
    final around = padding(context);
    final parts = slivers;
    if (parts == null) {
      return StatusBarScrim(
        child: ListView(controller: controller, padding: around, children: children!),
      );
    }
    return StatusBarScrim(
      child: CustomScrollView(
        controller: controller,
        slivers: [
          SliverPadding(padding: EdgeInsets.only(top: around.top)),
          for (final sliver in parts)
            SliverPadding(
              // Told apart as the sliver inside is, which keeps its state when the ones around it come and go
              key: sliver.key == null ? null : ValueKey('frame:${sliver.key}'),
              padding: EdgeInsets.only(left: around.left, right: around.right),
              sliver: sliver,
            ),
          SliverPadding(padding: EdgeInsets.only(bottom: around.bottom)),
        ],
      ),
    );
  }
}
