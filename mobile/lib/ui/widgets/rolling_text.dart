import 'package:material_ui/material_ui.dart';

import '../theme/loop.dart';
import '../theme/motion.dart';

/// Text whose characters roll up into their line one after another, as the digits of a code do: when it is first shown, when [roll]
/// changes, and when text arrives where there was none. Any other change of [text], such as one per step of a slider, shows at once.
/// The text is an ordinary [Text], which lays it out, so nothing around it moves while it rolls. Under reduced motion it shows at
/// once. A screen reader is given what the [Text] gives it, and no more.
class RollingText extends StatefulWidget {
  const RollingText({super.key, required this.text, this.style, this.colorOf, this.roll = 0});

  final String text;

  /// Merged over the default text style.
  final TextStyle? style;

  /// The colour of one character; null keeps the style's.
  final Color? Function(String character)? colorOf;

  /// A count the owner raises when the next [text] is to roll in.
  final int roll;

  /// How long one character takes to roll, and the longest wait between one character and the next: the timings of `CodeDigits`.
  static const each = Duration(milliseconds: 700);
  static const stagger = Duration(milliseconds: 35);

  /// The longest a whole text takes, however long it is.
  static const longest = Duration(milliseconds: 900);

  /// When the character at [index] of [count] starts to roll.
  static Duration delayOf(int index, int count) {
    if (count < 2) return Duration.zero;
    final spread = (longest - each) ~/ (count - 1);
    return (spread < stagger ? spread : stagger) * index;
  }

  @override
  State<RollingText> createState() => _RollingTextState();
}

class _RollingTextState extends State<RollingText> with SingleTickerProviderStateMixin {
  // At 1 the text is at rest
  late final AnimationController _controller = AnimationController(vsync: this, value: 1);
  final _glyphs = _Glyphs();
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _start();
    } else if (Motion.reduced(context)) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(RollingText old) {
    super.didUpdateWidget(old);
    if (old.roll != widget.roll || (old.text.isEmpty && widget.text.isNotEmpty)) {
      _start();
    } else if (old.text != widget.text) {
      _controller.value = 1;
    }
  }

  void _start() {
    final count = widget.text.characters.length;
    // A pinned scope draws the end of every one-shot effect
    if (count == 0 || Motion.reduced(context) || EffectsScope.pinnedOf(context) != null) {
      _controller.value = 1;
      return;
    }
    _controller.duration = RollingText.delayOf(count - 1, count) + RollingText.each;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _controller.dispose();
    _glyphs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var style = DefaultTextStyle.of(context).style.merge(widget.style);
    if (MediaQuery.boldTextOf(context)) style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    final colorOf = widget.colorOf;
    final spans = [
      for (final c in widget.text.characters)
        TextSpan(
          text: c,
          style: colorOf == null ? null : TextStyle(color: colorOf(c)),
        ),
    ];
    final text = Text.rich(TextSpan(children: spans), style: widget.style);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);

    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final rolling = _controller.value < 1;
        return CustomPaint(
          foregroundPainter: rolling
              ? _RollPainter(
                  glyphs: _glyphs,
                  span: TextSpan(style: style, children: spans),
                  scaler: scaler,
                  direction: direction,
                  elapsed: (_controller.duration ?? Duration.zero) * _controller.value,
                )
              : null,
          // Hidden while the painter draws it, and holding its room
          child: Visibility.maintain(visible: !rolling, child: text),
        );
      },
    );
  }
}

/// One character laid out on its own, and where it belongs in the whole text.
typedef _Glyph = ({int index, TextPainter painter, Offset at});

/// The characters of a rolling text, laid out once for a text and a width.
class _Glyphs {
  (TextSpan, double, TextScaler, TextDirection)? _key;
  final _list = <_Glyph>[];

  List<_Glyph> of(TextSpan span, double width, TextScaler scaler, TextDirection direction) {
    final key = (span, width, scaler, direction);
    if (key == _key) return _list;
    dispose();
    _key = key;
    final whole = TextPainter(text: span, textScaler: scaler, textDirection: direction)..layout(minWidth: width, maxWidth: width);
    final lines = whole.computeLineMetrics();
    var offset = 0;
    for (final (i, child) in (span.children ?? const <InlineSpan>[]).indexed) {
      final character = (child as TextSpan).text!;
      final boxes = whole.getBoxesForSelection(TextSelection(baseOffset: offset, extentOffset: offset + character.length));
      offset += character.length;
      if (character == ' ' || boxes.isEmpty) continue;
      final middle = (boxes.first.top + boxes.first.bottom) / 2;
      final line = lines.firstWhere((line) => middle < line.baseline + line.descent, orElse: () => lines.last);
      final painter = TextPainter(
        text: TextSpan(style: span.style, children: [child]),
        textScaler: scaler,
        textDirection: direction,
      )..layout();
      // On the baseline of its line, so it ends exactly where the text at rest draws it
      final top = line.baseline - painter.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      _list.add((index: i, painter: painter, at: Offset(boxes.first.left, top)));
    }
    whole.dispose();
    return _list;
  }

  void dispose() {
    for (final glyph in _list) {
      glyph.painter.dispose();
    }
    _list.clear();
    _key = null;
  }
}

/// Paints the characters [elapsed] into the roll, each in a window one line tall that it comes up into from below.
class _RollPainter extends CustomPainter {
  const _RollPainter({required this.glyphs, required this.span, required this.scaler, required this.direction, required this.elapsed});

  final _Glyphs glyphs;
  final TextSpan span;
  final TextScaler scaler;
  final TextDirection direction;
  final Duration elapsed;

  @override
  void paint(Canvas canvas, Size size) {
    final count = span.children?.length ?? 0;
    for (final glyph in glyphs.of(span, size.width, scaler, direction)) {
      final since = elapsed - RollingText.delayOf(glyph.index, count);
      if (since <= Duration.zero) continue;
      final rolled = Ease.roll.transform((since.inMicroseconds / RollingText.each.inMicroseconds).clamp(0.0, 1.0));
      final window = glyph.at & glyph.painter.size;
      canvas
        ..save()
        ..clipRect(window)
        ..translate(0, window.height * (1 - rolled));
      glyph.painter.paint(canvas, glyph.at);
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_RollPainter old) => old.elapsed != elapsed || old.span != span || old.scaler != scaler || old.direction != direction;
}
