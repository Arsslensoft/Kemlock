import 'package:cupertino_ui/cupertino_ui.dart' show CupertinoPage;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'app/app_shell.dart';
import 'app/autofill_host.dart';
import 'features/accounts/accounts_page.dart';
import 'features/generator/generator_page.dart';
import 'features/lock/lock_screen.dart';
import 'features/lock/setup_screen.dart';
import 'features/notes/note_page.dart';
import 'features/security/security_page.dart';
import 'features/security/space_report_page.dart';
import 'features/security_keys/spike_page.dart';
import 'features/sends/sends_page.dart';
import 'features/settings/about_page.dart';
import 'features/settings/settings_page.dart';
import 'features/settings/terms_page.dart';
import 'features/trash/trash_page.dart';
import 'features/vault/vault_page.dart';
import 'ui/ui.dart';
import 'vault/vault_controller.dart';

/// The routes of `router.tsx`, behind the vault gate `App.tsx` kept: setup
/// until a vault exists, the lock screen while it is locked, and the tabs,
/// About and Terms while it is open. Unlocking goes back to the page the
/// vault was locked on, though not to what a link asked the Codes page to
/// open there.
final routerProvider = Provider<GoRouter>((ref) {
  final phase = ValueNotifier(ref.read(vaultControllerProvider).phase);
  ref.onDispose(phase.dispose);
  var lastOpen = '/vault';
  // A note opens over the tab bar, on the root navigator, with the shell kept below it
  final root = GlobalKey<NavigatorState>();

  final router = GoRouter(
    navigatorKey: root,
    initialLocation: '/vault',
    refreshListenable: phase,
    redirect: (context, state) {
      final location = state.matchedLocation;
      switch (phase.value) {
        case VaultPhase.setup:
          // A vault made here starts on the Vault tab, not on a page of the one it replaces
          lastOpen = '/vault';
          return location == '/setup' ? null : '/setup';
        case VaultPhase.locked:
          return location == '/lock' ? null : '/lock';
        case VaultPhase.unlocked:
          if (location == '/setup' || location == '/lock') return lastOpen;
          if (location == '/') return '/vault';
          return null;
      }
    },
    routes: [
      GoRoute(path: '/', redirect: (_, _) => '/vault'),
      // The old addresses of the recovery codes, kept so links still land on them
      GoRoute(path: '/codes', redirect: (_, _) => '/accounts?recovery=1'),
      GoRoute(path: '/backup', redirect: (_, state) => _recoveryCodes(state.uri)),
      // About and Terms stood beside Settings before they opened over it
      GoRoute(path: '/about', redirect: (_, _) => '/settings/about'),
      GoRoute(path: '/terms', redirect: (_, _) => '/settings/terms'),
      GoRoute(path: '/setup', pageBuilder: (_, state) => _fade(state, const SetupScreen())),
      GoRoute(path: '/lock', pageBuilder: (_, state) => _fade(state, const LockScreen())),
      ...keySpikeRoutes(),
      ShellRoute(
        // NoTransitionPage avoids Android's translucent MaterialPage zoom-fade over LockScreen/SetupScreen on unlock
        pageBuilder: (context, state, child) => NoTransitionPage<void>(
          key: state.pageKey,
          child: AutofillHost(
            child: AppShell(location: state.matchedLocation, child: child),
          ),
        ),
        routes: [
          GoRoute(
            path: '/accounts',
            // `?open=<id>` opens that service's recovery codes, as a link to them does, and `?recovery=1` scrolls to the group;
            // `at` tells one such request from the last
            pageBuilder: (_, state) {
              final query = state.uri.queryParameters;
              return _rise(state, AccountsPage(openBackup: query['open'], recovery: query['recovery'] == '1', request: query['at']));
            },
          ),
          GoRoute(
            path: '/vault',
            pageBuilder: (_, state) => _rise(state, const VaultPage()),
            routes: [
              GoRoute(path: 'sends', parentNavigatorKey: root, pageBuilder: (_, state) => _over(state, const SendsPage())),
              // The Trash: what was deleted in the last 30 days, over the tab bar like Sends
              GoRoute(path: 'trash', parentNavigatorKey: root, pageBuilder: (_, state) => _over(state, const TrashPage())),
              // The Security hub: every report on the vault's logins and services, over the tab bar like Sends
              GoRoute(
                path: 'security',
                parentNavigatorKey: root,
                pageBuilder: (_, state) => _over(state, const SecurityPage()),
                routes: [
                  // The report of a space the account manages
                  GoRoute(
                    path: 'space/:id',
                    parentNavigatorKey: root,
                    pageBuilder: (_, state) {
                      final id = state.pathParameters['id']!;
                      return _over(state, SpaceReportPage(key: ValueKey(id), space: id));
                    },
                  ),
                ],
              ),
              GoRoute(
                path: 'notes/:id',
                parentNavigatorKey: root,
                pageBuilder: (_, state) {
                  final id = state.pathParameters['id']!;
                  // A page of its own for each note, so going from one note to another shows the other
                  return _over(state, NotePage(key: ValueKey(id), noteId: id));
                },
              ),
            ],
          ),
          GoRoute(path: '/generator', pageBuilder: (_, state) => _rise(state, const GeneratorPage())),
          GoRoute(
            path: '/settings',
            pageBuilder: (_, state) => _rise(state, const SettingsPage()),
            // Over Settings, for Back and an iPhone's swipe to return to it
            routes: [
              GoRoute(path: 'about', pageBuilder: (_, state) => _over(state, const AboutPage())),
              GoRoute(path: 'terms', pageBuilder: (_, state) => _over(state, const TermsPage())),
            ],
          ),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  ref.listen(vaultControllerProvider.select((s) => s.phase), (_, next) {
    if (phase.value == VaultPhase.unlocked && next != VaultPhase.unlocked) {
      // Asked of the router itself: the system's Back leaves a page without a redirect that could note it
      final open = router.routerDelegate.currentConfiguration.uri;
      // The Codes page's query asks it to open or scroll to something, once: an unlock must not open recovery codes again
      lastOpen = open.path == '/accounts' ? open.path : open.toString();
    }
    phase.value = next;
  });
  return router;
});

/// Where `/backup` lands, the address of the tab the recovery codes had: the Codes page at the card `open` names, or else at the
/// recovery codes.
String _recoveryCodes(Uri uri) {
  final open = uri.queryParameters['open'];
  return Uri(
    path: '/accounts',
    queryParameters: {if (open != null) 'open': open else 'recovery': '1', 'at': ?uri.queryParameters['at']},
  ).toString();
}

/// A page that rises into place, as the layout animated each new page.
/// Swapping the route with [NoTransitionPage] removes or hides the leaving
/// route on the first frame so two pages never paint over each other while
/// the new one fades in.
Page<void> _rise(GoRouterState state, Widget child) => NoTransitionPage<void>(
  key: state.pageKey,
  child: Rise(duration: const Duration(milliseconds: 450), child: child),
);

/// A page over another, on a solid backdrop that covers the one below. On an
/// iPhone it slides in from the side and a swipe from the left edge takes it
/// back, as on every iPhone page; elsewhere its content rises into place.
Page<void> _over(GoRouterState state, Widget child) => defaultTargetPlatform == TargetPlatform.iOS
    ? CupertinoPage<void>(
        key: state.pageKey,
        child: _OpaqueBackdrop(child: child),
      )
    : NoTransitionPage<void>(
        key: state.pageKey,
        child: _OpaqueBackdrop(
          child: Rise(duration: const Duration(milliseconds: 450), child: child),
        ),
      );

class _OpaqueBackdrop extends StatelessWidget {
  const _OpaqueBackdrop({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ColoredBox(color: context.palette.background, child: child);
}

/// The setup and lock screens come in whole, and the page that follows
/// covers them on its first frame: fading in, the lock screen let the page it locked and the
/// sheets over it, a shown password or a Recovery Kit's code, show through
/// for its first 300 ms. Its own content still eases in.
CustomTransitionPage<void> _fade(GoRouterState state, Widget child) => CustomTransitionPage(
  key: state.pageKey,
  child: child,
  transitionDuration: Duration.zero,
  reverseTransitionDuration: const Duration(milliseconds: 300),
  transitionsBuilder: (_, animation, _, child) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Ease.out),
    child: child,
  ),
);
