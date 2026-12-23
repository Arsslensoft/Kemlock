import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../i18n/messages.dart';
import '../ui/ui.dart';
import '../vault/vault_controller.dart';

/// The row at the top of a tab's page: the "Encrypted on device" chip and, at the right, the button that locks the vault.
class EncryptedBar extends ConsumerWidget {
  const EncryptedBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final b = context.bmc;
    return SizedBox(
      // 48, so the lock button's touch area is not cut at 40
      height: 48,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // The chip gives way on a narrow phone or with large text, and the lock button keeps its place
          Flexible(
            child: Container(
              height: 30,
              padding: const EdgeInsets.only(left: 9, right: 12),
              decoration: BoxDecoration(color: b.accentSoft, borderRadius: BorderRadius.circular(999)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.gpp_good_outlined, size: 16, color: b.accentText),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      context.t('accounts.encrypted'),
                      // As large as the chip's height holds: beyond it the letters were cut off top and bottom
                      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.6),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontFamily: fontSans, fontSize: 12, fontWeight: FontWeight.w600, color: b.accentText),
                    ),
                  ),
                ],
              ),
            ),
          ),
          PressScale(
            scale: 0.94,
            child: IconButton(
              onPressed: () => ref.read(vaultControllerProvider.notifier).lock(),
              tooltip: context.t('app.tooltip.lockVault'),
              padding: EdgeInsets.zero,
              style: IconButton.styleFrom(
                backgroundColor: p.paper,
                foregroundColor: p.textSecondary,
                fixedSize: const Size.square(40),
                minimumSize: const Size.square(40),
                // A 40 circle that answers a touch within 48
                tapTargetSize: MaterialTapTargetSize.padded,
                shape: CircleBorder(side: BorderSide(color: p.divider)),
              ),
              icon: const Icon(Icons.lock_rounded, size: 18),
            ),
          ),
        ],
      ),
    );
  }
}
