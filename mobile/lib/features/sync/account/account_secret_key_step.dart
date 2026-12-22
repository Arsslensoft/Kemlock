/// The field for a Secret Key typed, with the button that scans the QR of the Emergency Sheet instead: shared by the sign-in
/// step that asks for the key and by the account area's Secret Key sheet.
library;

import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../scan/qr_viewfinder.dart';
import '../sync_sheet_frame.dart';
import 'account_support.dart';

class SecretKeyEntryFields extends StatelessWidget {
  const SecretKeyEntryFields({
    super.key,
    required this.controller,
    required this.enabled,
    required this.scanning,
    required this.onScanning,
    required this.onScan,
    this.onSubmit,
  });

  final TextEditingController controller;
  final bool enabled;

  /// Whether the camera is on.
  final bool scanning;
  final ValueChanged<bool> onScanning;

  /// A QR the camera read.
  final ValueChanged<String> onScan;
  final VoidCallback? onSubmit;

  @override
  Widget build(BuildContext context) {
    if (scanning) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          QrViewfinder(onScan: onScan),
          TextButton(
            key: const ValueKey('secret-key-stop-scan'),
            style: inheritButtonStyle(context),
            onPressed: () => onScanning(false),
            child: Text(context.t('recovery.collect.stopScan')),
          ),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Expanded(
          child: accountField(
            context,
            controller: controller,
            label: context.t('kemlock.acct.secretKey.field'),
            helper: context.t('kemlock.acct.secretKey.fieldHelper'),
            enabled: enabled,
            mono: true,
            secret: true,
            fieldKey: const ValueKey('secret-key-field'),
            onSubmitted: onSubmit == null ? null : (_) => onSubmit!(),
          ),
        ),
        Tooltip(
          message: context.t('recovery.collect.scan'),
          child: FilledButton(
            key: const ValueKey('secret-key-scan'),
            style: FilledButton.styleFrom(
              backgroundColor: context.bmc.accentSoft,
              foregroundColor: context.bmc.accentText,
              minimumSize: const Size(56, 56),
              maximumSize: const Size(56, 56),
              padding: EdgeInsets.zero,
            ),
            onPressed: enabled ? () => onScanning(true) : null,
            child: const Icon(Icons.qr_code_scanner_rounded),
          ),
        ),
      ],
    );
  }
}
