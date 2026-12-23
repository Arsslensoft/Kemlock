// What an item's sheet says where the actions that change it would be, for an item of a space this account can't write, and
// what it says for one whose space is gone.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../models/vault_entry.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import 'hidden_passwords.dart';

class SpaceReadOnlyNotice extends StatelessWidget {
  const SpaceReadOnlyNotice({super.key});

  @override
  Widget build(BuildContext context) =>
      AppAlert(key: const ValueKey('space-read-only'), severity: AlertSeverity.info, child: Text(context.t('space.item.readOnly')));
}

/// Says that the space [entry] is in is gone (`HiddenPasswords.spaceGone`), and takes the item back to the person's own.
/// Takes no room for any other item.
class SpaceGoneNotice extends ConsumerWidget {
  const SpaceGoneNotice({super.key, required this.entry, this.save, this.moved});

  final VaultEntry<Object?> entry;

  /// Saves what is typed and not saved yet, before the item is taken home; false stops that. [moved] is told once it is.
  final Future<bool> Function()? save;
  final VoidCallback? moved;

  Future<void> _takeHome(WidgetRef ref) async {
    final notifier = ref.read(vaultControllerProvider.notifier);
    if (save != null && !await save!()) return;
    if (await notifier.moveToJustMe(entry)) moved?.call();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.spaceGone(entry.spaceId)))) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: AppAlert(
        key: const ValueKey('space-gone'),
        severity: AlertSeverity.info,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('space.item.gone')),
            TextButton(
              key: const ValueKey('space-gone-home'),
              onPressed: () => unawaited(_takeHome(ref)),
              child: Text(context.t('space.item.moveHome')),
            ),
          ],
        ),
      ),
    );
  }
}
