// What a login's sheet says about a request to change its password (docs/security-reports.md, section 13.5): a banner for the members
// who edit it while the request stands, a note for the manager who asked, and the button that asks the editors. The space report asks
// through [askPasswordChange] too.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/login.dart';
import '../../platform/network.dart' show offlineProvider;
import '../../ui/ui.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/space_policies_provider.dart';
import 'change_password_requests.dart';
import 'space_reports.dart';

/// Asks the editors of [login] to change its password, and tells how it went. Nothing is sent while offline mode is on.
Future<void> askPasswordChange(BuildContext context, Login login) async {
  // Through the app's container, not a widget's `ref`: the sheet may close while the request is on its way
  final container = ProviderScope.containerOf(context, listen: false);
  final messages = {
    PasswordRequestResult.sent: context.t('security.space.request.done'),
    PasswordRequestResult.offline: context.t('security.space.request.offline'),
    PasswordRequestResult.forbidden: context.t('security.space.request.forbidden'),
    PasswordRequestResult.failed: context.t('security.space.request.failed'),
  };
  final outcome = await container.read(changePasswordRequestsProvider.notifier).request(login);
  final server = outcome.homeServer;
  // The home server is only known now, and the sheet that asked may be gone: the app's messages, not the widget's context
  final homeOnly = server == null ? 'security.space.homeOnly' : 'security.space.homeOnly.named';
  final text = outcome.result == PasswordRequestResult.homeOnly
      ? container.read(messagesProvider).t(homeOnly, {'server': ?server})
      : messages[outcome.result]!;
  container.read(toastsProvider.notifier).show(text);
}

/// The request to change [login]'s password, on its sheet: nothing for a login of the vault's own, or that nobody asked about and the
/// account may not ask about.
class ChangePasswordRequestNotice extends ConsumerWidget {
  const ChangePasswordRequestNotice({super.key, required this.login});

  final Login login;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (spaceUuidOf(login) == null) return const SizedBox.shrink();
    final request = ref.watch(changePasswordRequestsProvider.select((requests) => requests.of(login)));
    // Only for a space whose chain this phone compared: a hold of hidden passwords gives no right to a request
    final policies = ref.watch(spacePoliciesProvider);
    final hidden = ref.watch(hiddenPasswordsProvider);
    final canEdit = mayEditRequestedLogin(policies, hidden, login);
    final mayAsk = mayAskPasswordChange(policies, hidden, login);
    final offline = ref.watch(offlineProvider);
    if (request != null && canEdit) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: AppAlert(
          key: const ValueKey('login-change-requested'),
          severity: AlertSeverity.warning,
          child: Text(context.t('security.space.request.banner')),
        ),
      );
    }
    if (request != null && mayAsk) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: AppAlert(
          key: const ValueKey('login-change-asked'),
          severity: AlertSeverity.info,
          child: Text(context.t('security.space.request.asked')),
        ),
      );
    }
    if (request == null && mayAsk) {
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: TextButton.icon(
          key: const ValueKey('login-ask-change'),
          onPressed: offline ? null : () => unawaited(askPasswordChange(context, login)),
          icon: const Icon(Icons.lock_reset_rounded, size: 18),
          label: Text(context.t('security.space.request.action')),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
