import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/backup/backup_nudge.dart';
import 'package:kemlock/i18n/messages.dart';
import 'package:kemlock/models/otp_account.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';

void main() {
  for (final scale in [1.0, 2.0]) {
    testWidgets('the reminder fits a small phone in French with text at $scale', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = await pumpScreen(
        tester,
        const Scaffold(
          body: Padding(padding: EdgeInsets.all(16), child: BackupNudge()),
        ),
        locale: AppLocale.fr,
        overrides: [vaultControllerProvider.overrideWith(_Held.new)],
      );

      expect(container.read(vaultControllerProvider).accounts, hasLength(3));
      expect(find.byType(FilledButton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

class _Held extends VaultController {
  @override
  VaultState build() => super.build().copyWith(
    accounts: [
      for (final id in ['a', 'b', 'c']) OtpAccount(id: id, issuer: id, label: '', secret: 'JBSWY3DPEHPK3PXP', addedAt: 1),
    ],
  );
}
