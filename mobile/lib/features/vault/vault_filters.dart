import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../accounts/tag_input.dart';
import '../settings/prefs.dart' show VaultSort;

/// A row of chips under the search box, scrolling sideways out to the screen's edges, the first of which clears the filter.
class _ChipRow extends StatelessWidget {
  const _ChipRow({required this.label, required this.chips});

  final String label;
  final List<Widget> chips;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    explicitChildNodes: true,
    label: label,
    child: LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height: TagChip.minTapSize,
        child: OverflowBox(
          minWidth: constraints.maxWidth + 32,
          maxWidth: constraints.maxWidth + 32,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              for (final (i, chip) in chips.indexed) ...[if (i > 0) const SizedBox(width: 6), chip],
            ],
          ),
        ),
      ),
    ),
  );
}

/// The tag chips of the Vault tab, All first: tap tags to show the items that have any of them, All to show everything again.
class VaultTagFilter extends StatelessWidget {
  const VaultTagFilter({super.key, required this.tags, required this.active, required this.onToggle, required this.onClear});

  final List<String> tags;
  final Set<String> active;
  final ValueChanged<String> onToggle;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => _ChipRow(
    label: context.t('vault.tagFilter'),
    chips: [
      TagChip(label: context.t('vault.tag.all'), medium: true, outlined: true, selected: active.isEmpty, onTap: onClear),
      for (final tag in tags) TagChip(label: tag, medium: true, outlined: true, selected: active.contains(tag), onTap: () => onToggle(tag)),
    ],
  );
}

/// The space chips of the Vault tab: every space with an item in it, and the vault's own, shown when the vault has items of a
/// space. [spaces] are the spaces' ids, [nameOf] their names, [active] the one shown (null for all, [ownSpace] for the vault's own).
class VaultSpaceFilter extends StatelessWidget {
  const VaultSpaceFilter({
    super.key,
    required this.spaces,
    required this.nameOf,
    required this.active,
    required this.ownSpace,
    required this.onSelect,
  });

  final List<String> spaces;
  final String Function(String spaceId) nameOf;
  final String? active;
  final String ownSpace;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) => _ChipRow(
    label: context.t('vault.spaceFilter'),
    chips: [
      TagChip(label: context.t('vault.space.all'), medium: true, outlined: true, selected: active == null, onTap: () => onSelect(null)),
      TagChip(
        label: context.t('vault.space.own'),
        medium: true,
        outlined: true,
        selected: active == ownSpace,
        icon: Icons.lock_outline_rounded,
        onTap: () => onSelect(ownSpace),
      ),
      for (final space in spaces)
        TagChip(
          label: nameOf(space),
          medium: true,
          outlined: true,
          selected: active == space,
          icon: Icons.group_outlined,
          onTap: () => onSelect(space),
        ),
    ],
  );
}

/// The words each sort order goes by.
String vaultSortLabel(BuildContext context, VaultSort sort) => context.t(switch (sort) {
  VaultSort.name => 'vault.sort.name',
  VaultSort.nameDesc => 'vault.sort.nameDesc',
  VaultSort.modified => 'vault.sort.modified',
  VaultSort.added => 'vault.sort.added',
  VaultSort.lastUsed => 'vault.sort.lastUsed',
});

/// The button beside the search box that picks the order, with the one in use ticked. Pinned items stay first whichever it is.
class VaultSortButton extends StatelessWidget {
  const VaultSortButton({super.key, required this.sort, required this.onSelect});

  final VaultSort sort;
  final ValueChanged<VaultSort> onSelect;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    // A node of its own: merged into the row's, the button's name covered the search box too
    return Semantics(
      container: true,
      button: true,
      child: PopupMenuButton<VaultSort>(
        tooltip: context.t('vault.sort'),
        onSelected: onSelect,
        position: PopupMenuPosition.under,
        constraints: const BoxConstraints(minWidth: 240, maxWidth: 320),
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: p.paper,
            borderRadius: BorderRadius.circular(15),
            border: Border.all(color: p.divider),
          ),
          child: Icon(Icons.sort_rounded, size: 20, color: p.textSecondary),
        ),
        itemBuilder: (context) => [
          for (final option in VaultSort.values)
            PopupMenuItem(
              value: option,
              padding: EdgeInsets.zero,
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                color: option == sort ? p.selected : null,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(vaultSortLabel(context, option), style: AppType.body1.copyWith(color: p.text)),
                    ),
                    if (option == sort) ...[const SizedBox(width: 16), Icon(Icons.check_rounded, size: 20, color: b.accentText)],
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
