import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/accounts/add_account_sheet.dart';
import '../features/backup/add_backup_service_sheet.dart';
import '../features/export/android_export.dart';
import '../features/export/credential_export_sheet.dart';
import '../features/import/credential_exchange.dart';
import '../features/import/import_sheet.dart';
import '../features/keys/key_reminders.dart';
import '../features/lock/enable_biometric_sheet.dart';
import '../features/lock/replace_key_sheet.dart';
import '../features/security/change_password_requests.dart';
import '../features/security/list_hits.dart';
import '../features/security/report_settings.dart';
import '../features/security/security_report.dart';
import '../features/sends/received_send_sheet.dart';
import '../features/share/share_flow.dart';
import '../features/vault/add_to_vault_sheet.dart';
import '../i18n/messages.dart';
import '../platform/credential_exchange.dart';
import '../platform/network.dart';
import '../platform/send_links.dart';
import '../platform/setup_links.dart';
import '../platform/shared_items.dart';
import '../ui/ui.dart';
import '../vault/vault_controller.dart';
import 'sync_host.dart';
import 'tab_bar.dart';
import 'two_pane.dart';

/// The open vault's frame, as `routes/_layout.tsx` drew it: the page, the
/// floating tab bar and its Add button, which adds an account, a backup
/// service on the Backup tab, or opens "Add to vault" on the Vault tab. It
/// also offers biometric unlock after an
/// unlock, when the vault controller says the phone can.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> {
  @override
  void initState() {
    super.initState();
    // Both effects are listened to, not read: a provider no one listens to is paused, and its listeners with it.
    // Moves the old device preferences of the report checks into the synced settings, and follows those
    // settings (docs/security-reports.md, section 7)
    ref.listenManual(reportSettingsEffectsProvider, (_, _) {});
    // Says, without a name, how many logins a refreshed breach list newly hits
    ref.listenManual(listHitEffectsProvider, (_, _) {});
    // Schedules the expiry reminders again when this phone's dismissals of shared items are read or change
    ref.listenManual(keyReminderEffectsProvider, (_, _) {});
    // Keeps the requests to change a password, which an edit that changes one takes back (docs/security-reports.md, section 13.5)
    ref.listenManual(changePasswordRequestsProvider, (_, _) {});
    // Asks Have I Been Pwned and 2FA Directory for newer lists, at most once a day, when the account has that
    // turned on (the synced listRefresh), and when it is turned on (openspec: breach-alerts)
    ref.listenManual(listRefreshProvider, (_, on) {
      if (on) unawaited(updateReportLists(ref));
    }, fireImmediately: true);
    // The refresh that offline mode held back runs when offline mode is turned off, if it is on and due
    ref.listenManual(offlineProvider, (_, offline) {
      if (!offline) unawaited(updateReportLists(ref));
    });
    ref.listenManual(vaultControllerProvider.select((s) => s.offerBiometric), (_, offer) {
      if (!offer) return;
      // After the frame: the listener can fire while the shell is first built, when no provider may change.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !ref.read(vaultControllerProvider).offerBiometric) return;
        ref.read(vaultControllerProvider.notifier).biometricOffered();
        unawaited(showEnableBiometricSheet(context));
      });
    }, fireImmediately: true);
    // A vault whose key was in an old biometric entry is offered a new one, once, after it opens
    // (openspec: replace-vault-key-pair, decision 8).
    ref.listenManual(vaultControllerProvider.select((s) => s.offerKeyReplacement), (_, offer) {
      if (!offer) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !ref.read(vaultControllerProvider).offerKeyReplacement) return;
        unawaited(ref.read(vaultControllerProvider.notifier).keyReplacementOffered());
        unawaited(showReplaceKeySheet(context, exposed: true));
      });
    }, fireImmediately: true);
    // A set-up link another app handed over, which waited while the vault was locked.
    ref.listenManual(pendingSetupLinkProvider, (_, link) {
      if (link == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final pending = mounted ? ref.read(pendingSetupLinkProvider.notifier).take() : null;
        if (pending != null) unawaited(showAddAccountSheet(context, link: pending));
      });
    }, fireImmediately: true);
    // A Send link another app shared: it opens the Send, with no account (plan add-sends, design 9).
    ref.listenManual(pendingSendLinkProvider, (_, link) {
      if (link == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final pending = mounted ? ref.read(pendingSendLinkProvider.notifier).take() : null;
        if (pending != null) unawaited(openSendLinkText(context, ref, pending));
      });
    }, fireImmediately: true);
    // Another app's export on iOS 26, whose token waited while the vault was locked: the Import sheet takes
    // it and reads the export now that a vault is open (plan add-credential-exchange, design decision 7).
    ref.listenManual(pendingCredentialExchangeProvider, (_, token) {
      if (token == null) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final taken = mounted ? ref.read(pendingCredentialExchangeProvider.notifier).take() : null;
        if (taken != null) {
          unawaited(showImportSheet(context, transfer: IosTransfer(taken)));
        }
      });
    }, fireImmediately: true);
    // Another app's request for an export on Android, which waited while the vault was locked: the export
    // sheet takes it, names the app, and asks the owner before anything is read (plan task 8.4).
    ref.listenManual(pendingExportRequestProvider, (_, request) {
      if (request == null) {
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        final requests = ref.read(pendingExportRequestProvider.notifier);
        final taken = requests.take();
        if (taken != null) {
          // The request's five minutes run on while the sheet has it, and stop when the sheet sends or cancels
          final target = AndroidExportTarget(
            ref.read(credentialExportProvider),
            taken,
            onSettled: requests.settled,
            expired: requests.expired,
          );
          unawaited(showCredentialExportSheet(context, target: target));
        }
      });
    }, fireImmediately: true);
    // An item another app shared, which waited while the vault was locked (openspec: add-share-extension).
    ref.listenManual(pendingShareProvider, (_, item) {
      if (item == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(offerSharedItem(context, ref));
      });
    }, fireImmediately: true);
  }

  void _add(AppTab tab) => unawaited(switch (tab) {
    AppTab.backup => showAddBackupServiceSheet(context),
    AppTab.vault => showAddToVaultSheet(context),
    AppTab.codes || AppTab.settings => showAddAccountSheet(context),
  });

  String _addLabel(AppTab tab) => context.t(switch (tab) {
    AppTab.backup => 'nav.addBackup',
    AppTab.vault => 'nav.addToVault',
    AppTab.codes || AppTab.settings => 'nav.addAccount',
  });

  /// The wide layout (a tablet or a desktop window): a navigation rail with the Add button above it in place of the floating tab
  /// bar, and, on the Vault and Codes tabs, the list beside the detail of the item chosen.
  Widget _wide(BuildContext context, AppTab tab) {
    final p = context.palette;
    final b = context.bmc;
    final media = MediaQuery.of(context);
    const railWidth = 88.0;
    final region = Size(media.size.width - railWidth - 1, media.size.height);
    // Only a tab's own page has a list; its pages beneath (a note, the sends) fill the region
    final listed = const ['/', '/accounts', '/vault'].contains(widget.location);
    final page = LoopGate(child: widget.child);
    return SyncHost(
      child: Scaffold(
        backgroundColor: p.background,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            const Positioned.fill(child: AmbientLight(lights: 2)),
            Positioned.fill(
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: tab.index,
                    labelType: NavigationRailLabelType.all,
                    backgroundColor: Colors.transparent,
                    indicatorColor: b.accentSoft,
                    minWidth: railWidth,
                    leading: Padding(
                      padding: const EdgeInsets.only(top: 12, bottom: 16),
                      child: FloatingActionButton(
                        heroTag: null,
                        onPressed: () => _add(tab),
                        tooltip: _addLabel(tab),
                        backgroundColor: p.primary,
                        foregroundColor: p.onPrimary,
                        child: const Icon(Icons.add_rounded, size: 28),
                      ),
                    ),
                    destinations: [
                      for (final destination in AppTab.values)
                        NavigationRailDestination(icon: Icon(destination.icon), label: Text(context.t(destination.labelId))),
                    ],
                    onDestinationSelected: (index) => context.go(AppTab.values[index].path),
                  ),
                  VerticalDivider(width: 1, thickness: 1, color: p.divider),
                  Expanded(
                    child: MediaQuery(
                      data: media.copyWith(size: region),
                      child: WideLayout(
                        child: listed && (tab == AppTab.vault || tab == AppTab.codes) ? TwoPane(key: ValueKey(tab), list: page) : page,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = AppTab.of(widget.location);
    final safe = MediaQuery.paddingOf(context);
    final window = MediaQuery.sizeOf(context);
    if (isWideWidth(window.width, shortestSide: window.shortestSide)) return _wide(context, tab);
    return SyncHost(
      child: Scaffold(
        backgroundColor: context.palette.background,
        resizeToAvoidBottomInset: false,
        body: Stack(
          children: [
            // The lights lie under the page and stay put while it scrolls. The gate stops the loops of the tab pages,
            // which live in a navigator of their own, while a sheet covers the shell.
            const Positioned.fill(child: AmbientLight(lights: 2)),
            Positioned.fill(child: LoopGate(child: widget.child)),
            Positioned(
              left: 16,
              right: 16,
              bottom: safe.bottom + 22,
              child: Center(
                child: AppTabBar(
                  active: tab,
                  onSelect: (next) => context.go(next.path),
                  addLabel: _addLabel(tab),
                  onAdd: () => _add(tab),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
