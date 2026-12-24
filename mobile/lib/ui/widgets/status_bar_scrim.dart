import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// Keeps the clock and the phone's other signs readable over a page that
/// scrolls under them: once [child]'s vertical scroll view has content above
/// its top edge, the page's ground covers the status bar and fades out just
/// below it. At rest nothing is drawn, so the page's lights reach the top.
class StatusBarScrim extends StatefulWidget {
  const StatusBarScrim({super.key, required this.child});

  final Widget child;

  @override
  State<StatusBarScrim> createState() => _StatusBarScrimState();
}

class _StatusBarScrimState extends State<StatusBarScrim> {
  /// How far the ground fades out below the status bar.
  static const _fade = 10.0;

  var _under = false;

  void _read(ScrollMetrics metrics) {
    if (metrics.axis != Axis.vertical || !mounted) return;
    // What lies above the top edge: a view that starts at its end counts from there
    final above = metrics.axisDirection == AxisDirection.up ? metrics.extentAfter : metrics.extentBefore;
    if ((above > 1) != _under) setState(() => _under = !_under);
  }

  @override
  Widget build(BuildContext context) {
    final height = MediaQuery.paddingOf(context).top;
    final ground = context.palette.background;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _read(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (notification) {
          if (notification.depth == 0) _read(notification.metrics);
          return false;
        },
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            widget.child,
            if (height > 0)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                height: height + _fade,
                child: IgnorePointer(
                  child: AnimatedOpacity(
                    key: const ValueKey('status-bar-scrim'),
                    opacity: _under ? 1 : 0,
                    duration: const Duration(milliseconds: 120),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [ground, ground, ground.withValues(alpha: 0)],
                          stops: [0, height / (height + _fade), 1],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
