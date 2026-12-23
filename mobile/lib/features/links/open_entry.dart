// Opens a linked item, whatever its kind, from the link that names it: the sheet of the kind, or for a note its page and for a
// backup-codes entry its card on the Codes page. One place, so a new kind of item is opened from every sheet by adding it here.

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/backup_service.dart';
import '../../models/contact.dart';
import '../../models/identity.dart';
import '../../models/key_account.dart';
import '../../models/login.dart';
import '../../models/otp_account.dart';
import '../../models/passkey.dart';
import '../../models/payment_card.dart';
import '../../models/secure_note.dart';
import '../../models/vault_entry.dart';
import '../../models/vault_file.dart';
import '../../models/vault_key.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../accounts/account_sheet.dart';
import '../accounts/key_account_sheet.dart';
import '../cards/card_sheet.dart';
import '../contacts/contact_sheet.dart';
import '../files/file_sheet.dart';
import '../identities/identity_sheet.dart';
import '../keys/key_sheet.dart';
import '../logins/login_sheet.dart';
import '../passkeys/passkey_sheet.dart';
import 'link_view.dart';

/// Opens [entry]: its sheet over the one this is called from, or its page after the sheets are closed.
Future<void> openLinkedEntry(BuildContext context, WidgetRef ref, VaultEntry<Object?> entry) async {
  switch (entry) {
    case final Login login:
      await showLoginSheet(context, login);
    case final PaymentCard card:
      await showCardSheet(context, card);
    case final Identity identity:
      await showIdentitySheet(context, identity);
    case final Passkey passkey:
      await showPasskeySheet(context, passkey);
    case final VaultKey key:
      await showKeySheet(context, key);
    case final Contact contact:
      await showContactSheet(context, contact);
    case final KeyAccount account:
      await showKeyAccountSheet(context, account: account);
    case final OtpAccount account:
      final vault = ref.read(vaultControllerProvider.notifier);
      await showAccountSheet(
        context,
        account: account,
        onUpdate: (updated, {collection, from}) => unawaited(vault.updateAccount(updated, collection: collection, from: from)),
        onDelete: (id) => unawaited(_confirmDeleteAccount(context, ref, id)),
      );
    case final SecureNote note:
      _openPage(context, '/vault/notes/${note.id}');
    case final BackupService service:
      _openPage(
        context,
        Uri(path: '/accounts', queryParameters: {'open': service.id, 'at': '${++_backupRequests}'}).toString(),
        tab: '/accounts',
      );
    case final VaultFile file:
      await showFileSheet(context, file);
    default:
      ref.read(toastsProvider.notifier).show(context.t('links.snack.cannotOpen'), severity: ToastSeverity.info);
  }
}

/// How many times a link has asked the Codes page to open a card, so each asks again even for the card that is open.
var _backupRequests = 0;

/// Opens the page at [location] with the sheets above the current page closed. The page goes on top of the one the link was
/// followed from, so what that page holds unsaved (a note being written, with its link to this one) is still there when the person
/// comes back. A page that is a tab ([tab]) and is what is on screen takes its own place instead, as it is told what to open.
void _openPage(BuildContext context, String location, {String? tab}) {
  final router = GoRouter.of(context);
  Navigator.of(context, rootNavigator: true).popUntil((route) => route is! PopupRoute);
  // The topmost page, not the address: a page pushed over the tab, such as a note, leaves the address at the tab's
  final top = router.routerDelegate.currentConfiguration.last;
  if (tab == null || top.matchedLocation != tab) {
    unawaited(router.push<void>(location));
  } else if (top is ImperativeRouteMatch) {
    // The tab's page pushed over another: going to it would drop the pages under it, so only the pushed one is replaced
    unawaited(router.pushReplacement<void>(location));
  } else {
    router.go(location);
  }
}

/// Asks, then removes the account [id]: the sheet that opened it already closed, as the Codes tab's own sheet does.
Future<void> _confirmDeleteAccount(BuildContext context, WidgetRef ref, String id) async {
  if (!context.mounted) {
    return;
  }
  final account = ref.read(vaultControllerProvider).accounts.where((a) => a.id == id).firstOrNull;
  if (account == null) {
    return;
  }
  final confirmed = await showConfirmDialog(
    context,
    icon: const Icon(Icons.delete_outline_rounded),
    title: context.t('app.deleteAccount.title'),
    body: Text(context.t('app.deleteAccount.body', {'name': entryName(account)})),
    cancelLabel: context.t('app.deleteAccount.cancel'),
    confirmLabel: context.t('app.deleteAccount.confirm'),
  );
  if (confirmed && context.mounted) {
    await ref.read(vaultControllerProvider.notifier).deleteAccount(account);
  }
}
