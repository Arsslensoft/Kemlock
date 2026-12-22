import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/vault/shown_filter.dart';
import 'package:kemlock/features/vault/vault_items.dart';
import 'package:kemlock/features/vault/vault_page.dart';

/// Shows [filter] on the Vault tab, which starts on Logins: every kind unless told otherwise. It holds until the tab is left,
/// and can be set on an empty vault, which shows no filter to tap.
Future<void> showKinds(WidgetTester tester, [VaultFilter filter = VaultFilter.all]) async {
  final page = tester.element(find.byType(VaultPage, skipOffstage: false));
  ProviderScope.containerOf(page).read(shownVaultFilterProvider.notifier).show(filter);
  await tester.pumpAndSettle();
}
