import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// A checkbox with its words beside it. The box stands where the text above and below it starts, in the middle of the title's first
/// line; a Material checkbox brings a margin of its own that sets it apart. The whole row turns it on and off.
class CheckRow extends StatelessWidget {
  const CheckRow({super.key, required this.value, required this.onChanged, required this.title, this.hint, this.focusNode});

  final bool value;

  /// Null when it can't be changed now.
  final ValueChanged<bool>? onChanged;
  final String title;

  /// What it means, in smaller letters under [title].
  final String? hint;
  final FocusNode? focusNode;

  /// The painted box of a Material checkbox.
  static const double _box = 18;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final onChanged = this.onChanged;
    final style = AppType.body1.copyWith(color: onChanged == null ? p.textSecondary : p.text);
    final line = MediaQuery.textScalerOf(context).scale(style.fontSize!) * (style.height ?? 1.4);
    return MergeSemantics(
      // Its own Material, so the touch shows over a dialog's or a notice's paper too
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          focusNode: focusNode,
          onTap: onChanged == null ? null : () => onChanged(!value),
          borderRadius: BorderRadius.circular(8),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
            child: Center(
              heightFactor: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      height: line,
                      child: Center(
                        child: SizedBox.square(
                          dimension: _box,
                          child: ExcludeFocus(
                            child: Checkbox(
                              value: value,
                              onChanged: onChanged == null ? null : (on) => onChanged(on ?? false),
                              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: style),
                          if (hint case final hint?) ...[
                            const SizedBox(height: 2),
                            Text(hint, style: AppType.caption.copyWith(color: p.textSecondary)),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
