import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';
import '../theme/effects.dart';
import 'status_tag.dart';

/// The small spaced capitals above a group, in faint ink.
class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.padding = const EdgeInsets.fromLTRB(6, 26, 6, 8)});

  final String text;

  /// Around the label: 26 above, 8 below and 6 at the sides by default.
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Semantics(
      header: true,
      child: Text(text.toUpperCase(), style: AppType.overline.copyWith(color: context.bmc.faint)),
    ),
  );
}

/// A rounded paper card (22px corners, a divider edge) that holds rows.
class GroupCard extends StatelessWidget {
  const GroupCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Material(
      color: p.paper,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: BorderSide(color: p.divider),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }
}

/// A section of a settings-style page: an optional [label] over a card of
/// [children], usually [GroupRow]s (mark the first one `first`).
class Group extends StatelessWidget {
  const Group({super.key, this.label, required this.children});

  final String? label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (label != null) SectionLabel(label!),
      GroupCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    ],
  );
}

/// Whether the phone's text is at one of its accessibility sizes, where a row puts its value or button under its texts.
bool rowStacks(BuildContext context) => MediaQuery.textScalerOf(context).scale(10) > 15;

/// A row's control that a tap anywhere on the row works too, as a switch does.
abstract interface class RowToggle {
  /// What a tap does, or null while the control takes none.
  VoidCallback? get toggle;
}

/// A row in a [Group]: an optional [icon] in a small tile, the [primary]
/// text with a [secondary] line under it, then a [value] or a [control] on
/// the right. With [onTap] and no control the whole row is a button with a
/// chevron, or with a [tag] in the chevron's place. A hairline separates it
/// from the row above, unless it is [first]. [secondaryStyle] changes how
/// the secondary line is written, and [secondarySemanticsLabel] what is
/// read out for it, for a line shortened for the eye such as a fingerprint.
/// [danger] paints it red, for actions like deleting; [accent] paints its
/// tile in the accent colour with a soft standing glow, and
/// [muted] its primary text faint, for an item that is no longer in use.
/// [warning] paints the tile and the secondary line amber, for something to
/// put right. A [leading] tile of 44 takes the icon's place, and an
/// [action] is a button of its own at the end, beside the row's. With
/// [labelled] the texts swap weights, a small label over a value, and
/// [selected] says the row is the one shown beside the list.
class GroupRow extends StatelessWidget {
  const GroupRow({
    super.key,
    this.icon,
    required this.primary,
    this.secondary,
    this.secondaryStyle,
    this.secondarySemanticsLabel,
    this.value,
    this.control,
    this.tag,
    this.onTap,
    this.danger = false,
    this.accent = false,
    this.muted = false,
    this.first = false,
    this.warning = false,
    this.leading,
    this.action,
    this.tagBelow = false,
    this.labelled = false,
    this.selected = false,
    this.inset = 14,
  });

  final Widget? icon;
  final String primary;
  final String? secondary;

  /// Merged over the secondary line's style: the monospace face for a fingerprint.
  final TextStyle? secondaryStyle;

  /// What a screen reader says for the secondary line, when that is not its text.
  final String? secondarySemanticsLabel;

  /// Shown on the right in secondary text; usually a [Text].
  final Widget? value;

  /// Shown on the right instead of a chevron, such as a [Switch].
  final Widget? control;

  /// A small tag on the right, such as a [StatusTag]. A row with [onTap]
  /// shows it where its chevron would be, and is still a button.
  final Widget? tag;
  final VoidCallback? onTap;
  final bool danger;

  /// The tile in the accent colour on its soft ground.
  final bool accent;

  /// The primary text in faint ink.
  final bool muted;
  final bool first;

  /// The tile and the secondary line in the warning colour.
  final bool warning;

  /// A tile of its own, 44 wide, in place of [icon].
  final Widget? leading;

  /// A button at the row's end, outside what [onTap] answers, which takes the chevron's place.
  final Widget? action;

  /// [tag] under the texts rather than beside them, for a row too narrow for both.
  final bool tagBelow;

  /// [primary] as the small label over [secondary], which is the value: a field of an item's sheet.
  final bool labelled;

  /// Read out as selected: the row whose item the detail pane of the wide layout holds.
  final bool selected;

  /// The space at the row's sides: none for a row that stands in a sheet without a card around it, in line with the texts and
  /// fields above and under it.
  final double inset;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final tappable = onTap != null && control == null;
    // From the phone's accessibility text sizes, what stands at the right would leave the texts a letter a line: it goes under them
    final below = rowStacks(context);
    final shownValue = value == null
        ? null
        : DefaultTextStyle.merge(
            style: AppType.body2.copyWith(color: p.textSecondary),
            child: value!,
          );
    final tileInk = danger
        ? p.error
        : warning
        ? p.warning
        : accent
        ? b.accentText
        : p.textSecondary;
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Padding(
        padding: EdgeInsets.only(left: inset, right: action == null ? inset : 4),
        child: Row(
          children: [
            if (leading != null) ...[
              leading!,
              const SizedBox(width: 14),
            ] else if (icon != null) ...[
              ExcludeSemantics(
                child: Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: danger
                        ? b.dangerSoft
                        : warning
                        ? b.warnSoft
                        : accent
                        ? b.accentSoft
                        : b.raised,
                    borderRadius: BorderRadius.circular(10),
                    boxShadow: accent && !danger && !warning ? StandingGlow.tile(b) : null,
                  ),
                  // A tile holds an icon, or a few letters such as "PGP"
                  child: DefaultTextStyle.merge(
                    style: TextStyle(fontFamily: fontSans, fontSize: 12, fontWeight: FontWeight.w600, height: 1, color: tileInk),
                    child: IconTheme.merge(
                      data: IconThemeData(size: 18, color: tileInk),
                      child: icon!,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(vertical: secondary != null || below ? 8 : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      primary,
                      style: labelled
                          ? AppType.caption.copyWith(color: p.textSecondary)
                          : AppType.body1.copyWith(
                              fontWeight: FontWeight.w500,
                              letterSpacing: 0,
                              color: danger
                                  ? p.error
                                  : muted
                                  ? b.faint
                                  : p.text,
                            ),
                    ),
                    if (secondary != null)
                      Text(
                        secondary!,
                        semanticsLabel: secondarySemanticsLabel,
                        style:
                            (labelled
                                    ? AppType.body1.copyWith(fontSize: 16, fontWeight: FontWeight.w500, letterSpacing: 0, color: p.text)
                                    : AppType.caption.copyWith(color: warning ? p.warning : p.textSecondary))
                                .merge(secondaryStyle),
                      ),
                    if (tag != null && tagBelow) Padding(padding: const EdgeInsets.only(top: 4), child: tag),
                    if (below)
                      for (final part in [?shownValue, ?control]) Padding(padding: const EdgeInsets.only(top: 4), child: part),
                  ],
                ),
              ),
            ),
            if (!below)
              for (final part in [?shownValue, ?control]) ...[const SizedBox(width: 14), part],
            // A long tag wraps within two fifths of the screen, so the texts keep their room on a narrow phone
            if (tag != null && !tagBelow) ...[
              const SizedBox(width: 14),
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.4),
                child: tag!,
              ),
            ],
            if (tappable && action == null && (tag == null || tagBelow)) ...[
              const SizedBox(width: 14),
              ExcludeSemantics(child: Icon(Icons.chevron_right_rounded, size: 20, color: b.faint)),
            ],
          ],
        ),
      ),
    );

    // A switch's row takes the tap for it; a screen reader still finds the switch itself
    // Most switches come wrapped in the label that names them
    final held = switch (control) {
      Semantics(:final child) => child,
      _ => control,
    };
    final toggle = held is RowToggle ? (held! as RowToggle).toggle : null;

    // A tappable row reads as one button; otherwise the row holds its texts and its control keeps its own semantics.
    final body = tappable
        ? MergeSemantics(
            child: Semantics(
              button: true,
              selected: selected ? true : null,
              child: InkWell(onTap: onTap, highlightColor: p.hover, child: content),
            ),
          )
        : toggle != null
        ? InkWell(
            onTap: toggle,
            excludeFromSemantics: true,
            highlightColor: p.hover,
            child: Semantics(container: true, child: content),
          )
        : Semantics(container: true, child: content);
    return CustomPaint(
      painter: first
          ? null
          : _SeparatorPainter(
              color: p.divider,
              inset: leading != null
                  ? inset + 58
                  : icon != null
                  ? inset + 46
                  : inset,
            ),
      child: action == null
          ? body
          : Row(
              children: [
                Expanded(child: body),
                Padding(padding: const EdgeInsets.only(right: 4), child: action),
              ],
            ),
    );
  }
}

/// The hairline above a row, starting at [inset] from the left.
class _SeparatorPainter extends CustomPainter {
  const _SeparatorPainter({required this.color, required this.inset});

  final Color color;
  final double inset;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(Rect.fromLTWH(inset, 0, size.width - inset, 1), Paint()..color = color);

  @override
  bool shouldRepaint(_SeparatorPainter old) => old.color != color || old.inset != inset;
}
