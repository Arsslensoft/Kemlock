import 'package:material_ui/material_ui.dart';

import '../i18n/messages.dart';
import '../ui/ui.dart';

/// The width of the list pane of the wide layout: a share of the window kept between these.
double listPaneWidth(double width) => (width * 0.38).clamp(380.0, 480.0);

/// The wide layout's two panes (window at least [wideBreakpoint] wide): [list], the page of a tab, beside the detail of the item
/// chosen in it. What the list would open as an item's bottom sheet opens in the detail pane instead (see [DetailPaneScope]), over a
/// placeholder; closing it, deleting the item or going Back shows the placeholder again. Phones don't build this.
class TwoPane extends StatefulWidget {
  const TwoPane({super.key, required this.list});

  final Widget list;

  @override
  State<TwoPane> createState() => _TwoPaneState();
}

class _TwoPaneState extends State<TwoPane> {
  final _navigator = GlobalKey<NavigatorState>();

  Future<T?> _open<T>(String label, WidgetBuilder builder) {
    final navigator = _navigator.currentState;
    if (navigator == null) return Future<T?>.value();
    // One detail at a time: a new one takes the place of the one before it
    navigator.popUntil((route) => route.isFirst);
    return navigator.push<T>(
      PageRouteBuilder<T>(
        settings: RouteSettings(name: label),
        // Hide the placeholder on frame one instead of cross-fading over it
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (context, _, _) => FadeIn(
          duration: Motion.colour,
          curve: Curves.linear,
          child: _Detail(
            label: label,
            child: Builder(builder: builder),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final listWidth = listPaneWidth(size.width);
    final media = MediaQuery.of(context);
    final p = context.palette;
    return Row(
      children: [
        SizedBox(
          width: listWidth,
          // The page lays itself out for the width it has, not the window's
          child: MediaQuery(
            data: media.copyWith(size: Size(listWidth, size.height)),
            child: DetailPaneScope(open: _open, child: widget.list),
          ),
        ),
        VerticalDivider(width: 1, thickness: 1, color: p.divider),
        Expanded(
          child: MediaQuery(
            data: media.copyWith(size: Size(size.width - listWidth - 1, size.height)),
            // Android's Back closes the detail first, and leaves the page only once the placeholder shows
            child: NavigatorPopHandler(
              onPopWithResult: (_) => _navigator.currentState?.maybePop(),
              // A route hides from screen readers what is painted before it in its container: here that is the pane, not the list
              child: Semantics(
                container: true,
                child: Navigator(
                  key: _navigator,
                  onGenerateRoute: (_) => PageRouteBuilder<void>(
                    pageBuilder: (context, _, _) => const Material(type: MaterialType.transparency, child: _Placeholder()),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// What the detail pane holds while no item is chosen.
class _Placeholder extends StatelessWidget {
  const _Placeholder();

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 360),
      child: EmptyState(
        icon: const Icon(Icons.chrome_reader_mode_outlined),
        title: context.t('app.detail.empty.title'),
        body: context.t('app.detail.empty.body'),
      ),
    ),
  );
}

/// An item's content in the detail pane: the sheet's content on paper, under the status bar, as wide as the sheets get and
/// with a button that closes it.
class _Detail extends StatelessWidget {
  const _Detail({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final safe = MediaQuery.paddingOf(context);
    // The keyboard pushes the detail up as it does a sheet: its fields stay in view
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, safe.top + 16, 16, safe.bottom + 16 + keyboard),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: sheetMaxWidth),
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            label: label,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: p.paper,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: b.line2),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(24),
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: AlignmentDirectional.centerEnd,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(0, 4, 4, 0),
                          child: IconButton(
                            tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                            icon: const Icon(Icons.close_rounded),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ),
                      ),
                      Flexible(child: InDetailPane(child: child)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
