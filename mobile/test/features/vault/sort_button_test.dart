import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/vault/vault_filters.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/vault/vault_controller.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_app.dart';
import '../../flows/flow_kit.dart';

void main() {
  testWidgets('the sort button is a node of its own, no wider than itself', (tester) async {
    final semantics = tester.ensureSemantics();
    final app = TestApp();
    await startApp(tester, app);
    await createVault(tester);
    // An empty vault shows no search box
    await app.container.read(vaultControllerProvider.notifier).addLogin(const Login(id: 'l1', name: 'Larkspur', addedAt: 0));
    await tester.pump(const Duration(seconds: 10));
    await tapOn(tester, tab('nav.vault'));

    expect(tester.getSemantics(find.byType(VaultSortButton)).rect.width, lessThanOrEqualTo(48));
    semantics.dispose();
  });
}
