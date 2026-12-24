import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../accounts/add_account_sheet.dart';
import '../backup/add_backup_service_sheet.dart';
import '../cards/card_edit_sheet.dart';
import '../contacts/add_contact_sheet.dart';
import '../contacts/add_person_sheet.dart';
import '../files/new_file.dart';
import '../identities/identity_edit_sheet.dart';
import '../keys/generate_key_sheet.dart';
import '../keys/import_key_sheet.dart';
import '../logins/login_edit_sheet.dart';
import 'shown_filter.dart';
import 'vault_items.dart';

/// The "Add" sheet, which the + button opens on every tab: one row per thing
/// Klavidor can take, the vault's kinds and the two kinds of code. [lead], the
/// Vault filter on show, puts that kind's row first; [codesFirst], on the
/// Codes tab, puts the codes first instead.
Future<void> showAddToVaultSheet(BuildContext context, {VaultFilter lead = VaultFilter.logins, bool codesFirst = false}) =>
    showAppBottomSheet<void>(
      context,
      label: context.t('vault.add.title'),
      builder: (_) => AddToVaultSheet(lead: lead, codesFirst: codesFirst),
    );

/// Opens [show]'s sheet, which adds an item of [kind]. Once it has, the Vault tab turns to that kind, unless what it shows
/// holds the item already: a card saved while it lists the logins would be nowhere to be seen.
Future<void> _addAndShow(BuildContext context, Future<void> Function(BuildContext) show, VaultFilter kind) async {
  final container = ProviderScope.containerOf(context, listen: false);
  int count() {
    final vault = container.read(vaultControllerProvider);
    return switch (kind) {
      VaultFilter.logins => vault.logins.length,
      VaultFilter.cards => vault.cards.length,
      VaultFilter.identities => vault.identities.length,
      VaultFilter.files => vault.files.length,
      // Other people's keys are listed with the vault's own
      VaultFilter.keys => vault.keys.length + vault.contacts.length,
      VaultFilter.all || VaultFilter.notes || VaultFilter.passkeys => 0,
    };
  }

  final before = count();
  await show(context);
  if (count() > before) container.read(shownVaultFilterProvider.notifier).showAdded(kind);
}

/// The rows of the vault's own kinds, in the order they are listed when none leads.
enum _VaultRow { login, card, identity, note, file, passkey, keys }

/// The sheet [showAddToVaultSheet] opens. Each row closes it and opens what it adds.
class AddToVaultSheet extends StatelessWidget {
  const AddToVaultSheet({super.key, this.lead = VaultFilter.logins, this.codesFirst = false});

  /// The kind whose row comes first, in the accent colour; [VaultFilter.all] leads with a login.
  final VaultFilter lead;

  /// Whether the codes come before the vault's kinds, with "2FA code" in the accent colour.
  final bool codesFirst;

  @override
  Widget build(BuildContext context) {
    // The page the sheet was opened from, which stays once the sheet closes
    final router = GoRouter.of(context);
    // Closes this sheet and opens [show]'s over the app
    void open(Future<void> Function(BuildContext) show, [VaultFilter? adds]) {
      final root = Navigator.of(context, rootNavigator: true).context;
      Navigator.of(context).pop();
      unawaited(adds == null ? show(root) : _addAndShow(root, show, adds));
    }

    GroupRow row(_VaultRow entry, {required bool first, required bool accent}) {
      final (IconData icon, String title, String body, VoidCallback onTap) = switch (entry) {
        _VaultRow.login => (
          VaultItemKind.login.icon,
          'vault.add.login',
          'vault.add.login.body',
          () => open(showLoginEditSheet, VaultFilter.logins),
        ),
        _VaultRow.card => (
          VaultItemKind.card.icon,
          'vault.add.card',
          'vault.add.card.body',
          () => open(showCardEditSheet, VaultFilter.cards),
        ),
        _VaultRow.identity => (
          VaultItemKind.identity.icon,
          'vault.add.identity',
          'vault.add.identity.body',
          () => open(showIdentityEditSheet, VaultFilter.identities),
        ),
        _VaultRow.note => (
          VaultItemKind.note.icon,
          'vault.add.note',
          'vault.add.note.body',
          () {
            Navigator.of(context).pop();
            // Over another tab the note's page is pushed, so Back returns there with what that tab holds; going to it would
            // put the Vault tab under it
            if (router.routerDelegate.currentConfiguration.last.matchedLocation == '/vault') {
              router.go('/vault/notes/new');
            } else {
              unawaited(router.push<void>('/vault/notes/new'));
            }
          },
        ),
        _VaultRow.file => (VaultItemKind.file.icon, 'files.add', 'files.add.body', () => open(addFileItem, VaultFilter.files)),
        _VaultRow.passkey => (VaultItemKind.passkey.icon, 'vault.add.passkey', 'vault.add.passkey.body', () => open(showPasskeyHelpSheet)),
        _VaultRow.keys => (VaultItemKind.key.icon, 'vault.add.keys', 'vault.add.keys.body', () => open(showAddKeysAndPeopleSheet)),
      };
      return GroupRow(first: first, accent: accent, icon: Icon(icon), primary: context.t(title), secondary: context.t(body), onTap: onTap);
    }

    final leading = switch (lead) {
      VaultFilter.all || VaultFilter.logins => _VaultRow.login,
      VaultFilter.cards => _VaultRow.card,
      VaultFilter.identities => _VaultRow.identity,
      VaultFilter.notes => _VaultRow.note,
      VaultFilter.files => _VaultRow.file,
      VaultFilter.passkeys => _VaultRow.passkey,
      VaultFilter.keys => _VaultRow.keys,
    };
    // Under the codes the vault's kinds keep their order, as none of them is what was asked for
    final entries = codesFirst
        ? _VaultRow.values
        : [
            leading,
            for (final entry in _VaultRow.values)
              if (entry != leading) entry,
          ];
    final vault = [for (final (index, entry) in entries.indexed) row(entry, first: index == 0, accent: index == 0 && !codesFirst)];
    final codes = [
      GroupRow(
        first: true,
        accent: codesFirst,
        icon: const Icon(Icons.timer_outlined),
        primary: context.t('vault.add.otp'),
        secondary: context.t('vault.add.otp.body'),
        onTap: () => open(showAddAccountSheet),
      ),
      GroupRow(
        icon: const Icon(Icons.confirmation_number_outlined),
        primary: context.t('vault.add.recovery'),
        secondary: context.t('vault.add.recovery.body'),
        onTap: () => open(showAddBackupServiceSheet),
      ),
    ];

    return _AddList(
      icon: const Icon(Icons.inventory_2_outlined),
      title: context.t('vault.add.title'),
      children: codesFirst
          ? [Group(children: codes), Group(label: context.t('nav.vault'), children: vault)]
          : [Group(children: vault), Group(label: context.t('nav.codes'), children: codes)],
    );
  }
}

/// "Keys and people", the second sheet "Add" opens for a key or a person, and the one asked for where a key is missing.
Future<void> showAddKeysAndPeopleSheet(BuildContext context) =>
    showAppBottomSheet<void>(context, label: context.t('vault.add.keys'), builder: (_) => const AddKeysAndPeopleSheet());

/// The sheet [showAddKeysAndPeopleSheet] opens: a key made or imported, someone else's key, or a person.
class AddKeysAndPeopleSheet extends StatelessWidget {
  const AddKeysAndPeopleSheet({super.key});

  @override
  Widget build(BuildContext context) {
    void open(Future<void> Function(BuildContext) show) {
      final root = Navigator.of(context, rootNavigator: true).context;
      Navigator.of(context).pop();
      unawaited(_addAndShow(root, show, VaultFilter.keys));
    }

    return _AddList(
      icon: Icon(VaultItemKind.key.icon),
      title: context.t('vault.add.keys'),
      children: [
        Group(
          children: [
            GroupRow(
              first: true,
              icon: const Icon(Icons.auto_awesome_rounded),
              primary: context.t('vault.add.generateKey'),
              secondary: context.t('vault.add.generateKey.body'),
              onTap: () => open(showGenerateKeySheet),
            ),
            GroupRow(
              icon: const Icon(Icons.file_open_outlined),
              primary: context.t('vault.add.importKey'),
              secondary: context.t('vault.add.importKey.body'),
              onTap: () => open(showImportKeySheet),
            ),
            GroupRow(
              icon: const Icon(Icons.person_add_alt_1_outlined),
              primary: context.t('vault.add.contact'),
              secondary: context.t('vault.add.contact.body'),
              onTap: () => open(showAddContactSheet),
            ),
            GroupRow(
              icon: const Icon(Icons.person_outline_rounded),
              primary: context.t('contacts.person.add'),
              secondary: context.t('contacts.person.add.menuBody'),
              onTap: () => open(showAddPersonSheet),
            ),
          ],
        ),
      ],
    );
  }
}

/// A heading over groups of rows, which scroll under it on a phone too short for them all.
class _AddList extends StatelessWidget {
  const _AddList({required this.icon, required this.title, required this.children});

  final Widget icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DialogHeading(icon: icon, title: title),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ),
    ],
  );
}

/// How passkeys get into the vault: a site or an app makes one, which the
/// phone saves to Klavidor once passkeys are on, or a Bitwarden export
/// brings them. Nothing here makes one.
Future<void> showPasskeyHelpSheet(BuildContext context) => showAppBottomSheet<void>(
  context,
  label: context.t('passkeys.how.title'),
  builder: (sheet) {
    final p = sheet.palette;
    Widget step(IconData icon, String id) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: p.textSecondary),
          const SizedBox(width: 12),
          Expanded(
            child: Text(sheet.t(id), style: AppType.body2.copyWith(color: p.text)),
          ),
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DialogHeading(icon: Icon(VaultItemKind.passkey.icon), title: sheet.t('passkeys.how.title')),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              step(Icons.add_moderator_outlined, 'passkeys.how.create'),
              step(Icons.login_rounded, 'passkeys.how.signIn'),
              step(Icons.file_upload_outlined, 'passkeys.how.import'),
              const SizedBox(height: 4),
              FilledButton(style: largeButtonStyle, onPressed: () => Navigator.of(sheet).pop(), child: Text(sheet.t('passkeys.how.done'))),
            ],
          ),
        ),
      ],
    );
  },
);
