import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/motion.dart';

/// One choice of a [SegmentedControl].
class SegmentOption<T> {
  const SegmentOption({required this.value, required this.label, this.icon});

  final T value;
  final String label;

  /// Shown before the label, at 17px.
  final Widget? icon;
}

/// What a [SegmentedControl] is to screen readers.
enum SegmentSemantics {
  /// It switches between panels: a tab bar of tabs.
  tabs,

  /// It picks a value: a group of radio buttons.
  radio,
}

/// Its height: 34 for [small], 44 for [medium].
enum SegmentSize { small, medium }

/// A pill-shaped control whose thumb slides between equal-width options.
/// It fills the width it is given; in a row, give it one (the settings use
/// 196). Arrow keys move the choice along. [semanticLabel] names the group
/// for screen readers. With [mono] the labels are set in Geist Mono.
class SegmentedControl<T> extends StatelessWidget {
  const SegmentedControl({
    super.key,
    required this.options,
    required this.value,
    required this.onChanged,
    required this.semanticLabel,
    this.semantics = SegmentSemantics.radio,
    this.size = SegmentSize.medium,
    this.mono = false,
    this.scrollable = false,
    this.iconsWhenTight = false,
  }) : assert(!iconsWhenTight || scrollable, 'only options as wide as their labels can be too wide for the row');

  final List<SegmentOption<T>> options;
  final T value;
  final ValueChanged<T> onChanged;
  final String semanticLabel;
  final SegmentSemantics semantics;
  final SegmentSize size;
  final bool mono;

  /// For many options: each is as wide as its label needs, and the row scrolls sideways when they don't all fit (the thumb follows the
  /// choice into view). Without it the options are of equal width and share the width given.
  final bool scrollable;

  /// The labels while they all fit the row, and only the icons when they don't, as the extension's tabs do: each option then keeps its
  /// label as its name for screen readers and as a tooltip. Every option needs an icon.
  final bool iconsWhenTight;

  /// The narrowest an option is as an icon: below it the row scrolls.
  static const _minIconWidth = 34.0;

  /// Whether the options show as icons in [available] pixels.
  bool _iconic(BuildContext context, double available, bool small) =>
      iconsWhenTight && _natural(context, small).fold(0.0, (sum, width) => sum + width) > available;

  /// The widths of the options in [available] pixels: equal, or, when [scrollable], as wide as each label needs (and no narrower than
  /// an equal share when they all fit).
  List<double> _widths(BuildContext context, double available, bool small) {
    if (!scrollable) {
      return List.filled(options.length, available / options.length);
    }
    if (_iconic(context, available, small)) {
      return List.filled(options.length, math.max(_minIconWidth, available / options.length));
    }
    final natural = _natural(context, small);
    final total = natural.fold(0.0, (sum, width) => sum + width);
    if (total >= available) {
      return natural;
    }
    final extra = (available - total) / options.length;
    return [for (final width in natural) width + extra];
  }

  /// The width each option's label needs.
  List<double> _natural(BuildContext context, bool small) {
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return [
      for (final option in options)
        (TextPainter(
              text: TextSpan(
                text: option.label,
                style: TextStyle(fontFamily: mono ? fontMono : fontSans, fontSize: small ? 12.5 : 13.5, fontWeight: FontWeight.w600),
              ),
              maxLines: 1,
              textDirection: direction,
              textScaler: scaler,
            )..layout()).width +
            (option.icon != null && !iconsWhenTight ? 23 : 0) +
            24,
    ];
  }

  int get _index => options.indexWhere((o) => o.value == value).clamp(0, options.length - 1);

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final delta = key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowDown
        ? 1
        : key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowUp
        ? -1
        : 0;
    if (delta == 0 || options.isEmpty) return KeyEventResult.ignored;
    onChanged(options[(_index + delta + options.length) % options.length].value);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final small = size == SegmentSize.small;
    final height = small ? 34.0 : 44.0;
    final hit = math.max(height, 48.0);
    final inset = (hit - height) / 2;
    final pad = small ? 3.0 : 4.0;
    final index = _index;
    final tabs = semantics == SegmentSemantics.tabs;
    final reduced = Motion.reduced(context);

    return Semantics(
      container: true,
      explicitChildNodes: true,
      role: tabs ? SemanticsRole.tabBar : SemanticsRole.radioGroup,
      label: semanticLabel,
      // No semantics of its own: the tabs must be the tab bar's direct children.
      child: Focus(
        includeSemantics: false,
        onKeyEvent: _onKey,
        // The pill is drawn [height] tall and centred in a box 48 tall, which the options fill from top to bottom: each answers a touch
        // within 48
        child: SizedBox(
          height: hit,
          child: Stack(
            children: [
              Positioned.fill(
                top: inset,
                bottom: inset,
                child: DecoratedBox(
                  decoration: BoxDecoration(color: b.raised, borderRadius: BorderRadius.circular(small ? 11 : 14)),
                ),
              ),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: pad),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final widths = _widths(context, constraints.maxWidth, small);
                    final iconic = _iconic(context, constraints.maxWidth, small);
                    final left = widths.take(index).fold(0.0, (sum, width) => sum + width);
                    final stack = Stack(
                      children: [
                        AnimatedPositioned(
                          duration: reduced ? Duration.zero : Motion.thumb,
                          curve: Ease.sheet,
                          left: left,
                          top: inset + pad,
                          bottom: inset + pad,
                          width: widths[index],
                          child: ExcludeSemantics(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: b.thumb,
                                borderRadius: BorderRadius.circular(small ? 8 : 10),
                                // 0 2px 8px rgba(0,0,0,.18)
                                boxShadow: const [BoxShadow(color: Color.fromRGBO(0, 0, 0, 0.18), offset: Offset(0, 2), blurRadius: 8)],
                              ),
                            ),
                          ),
                        ),
                        Positioned.fill(
                          child: Row(
                            // Each option is as tall as the box, so the touch area is 48 and not the label's height
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (final (i, option) in options.indexed)
                                SizedBox(
                                  width: widths[i],
                                  child: _Segment(
                                    key: ValueKey(option.value),
                                    option: option,
                                    showIcon: iconic || !iconsWhenTight,
                                    showLabel: !iconic,
                                    selected: i == index,
                                    tabs: tabs,
                                    small: small,
                                    mono: mono,
                                    color: i == index ? p.text : p.textSecondary,
                                    reduced: reduced,
                                    onTap: () => onChanged(option.value),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                    if (!scrollable) {
                      return stack;
                    }
                    return _Scrolling(
                      width: widths.fold(0.0, (sum, width) => sum + width),
                      left: left,
                      selectedWidth: widths[index],
                      child: stack,
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The options of a scrollable [SegmentedControl]: a row as wide as they are, scrolled sideways, which brings the chosen one into
/// view when the choice moves.
class _Scrolling extends StatefulWidget {
  const _Scrolling({required this.width, required this.left, required this.selectedWidth, required this.child});

  final double width;
  final double left;
  final double selectedWidth;
  final Widget child;

  @override
  State<_Scrolling> createState() => _ScrollingState();
}

class _ScrollingState extends State<_Scrolling> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_Scrolling oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.left == oldWidget.left || !_controller.hasClients) {
      return;
    }
    final position = _controller.position;
    final start = position.pixels;
    final end = start + position.viewportDimension;
    final target = widget.left < start
        ? widget.left
        : widget.left + widget.selectedWidth > end
        ? widget.left + widget.selectedWidth - position.viewportDimension
        : null;
    if (target == null) {
      return;
    }
    final offset = target.clamp(position.minScrollExtent, position.maxScrollExtent);
    // animateTo refuses a zero duration, so reduced motion jumps
    if (Motion.reduced(context)) {
      _controller.jumpTo(offset);
    } else {
      _controller.animateTo(offset, duration: Motion.thumb, curve: Ease.sheet);
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    controller: _controller,
    scrollDirection: Axis.horizontal,
    child: SizedBox(width: widget.width, child: widget.child),
  );
}

class _Segment<T> extends StatelessWidget {
  const _Segment({
    super.key,
    required this.option,
    required this.showIcon,
    required this.showLabel,
    required this.selected,
    required this.tabs,
    required this.small,
    required this.mono,
    required this.color,
    required this.reduced,
    required this.onTap,
  });

  final SegmentOption<T> option;
  final bool showIcon;
  final bool showLabel;
  final bool selected;
  final bool tabs;
  final bool small;
  final bool mono;
  final Color color;
  final bool reduced;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    role: tabs ? SemanticsRole.tab : null,
    selected: tabs ? selected : null,
    inMutuallyExclusiveGroup: tabs ? null : true,
    checked: tabs ? null : selected,
    label: option.label,
    onTap: onTap,
    excludeSemantics: true,
    child: showLabel ? _face() : Tooltip(message: option.label, excludeFromSemantics: true, child: _face()),
  );

  Widget _face() => GestureDetector(
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: TweenAnimationBuilder<Color?>(
      tween: ColorTween(end: color),
      duration: reduced ? Duration.zero : const Duration(milliseconds: 300),
      curve: Ease.css,
      builder: (context, color, _) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (option.icon != null && showIcon)
            IconTheme.merge(
              data: IconThemeData(size: showLabel ? 17 : 19, color: color),
              child: option.icon!,
            ),
          if (option.icon != null && showIcon && showLabel) const SizedBox(width: 6),
          if (showLabel)
            Flexible(
              child: Text(
                option.label,
                // As large as an option's height holds
                textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.4),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: mono ? fontMono : fontSans,
                  fontSize: small ? 12.5 : 13.5,
                  fontWeight: FontWeight.w600,
                  color: color,
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
