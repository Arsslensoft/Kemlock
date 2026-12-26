// What the tests of the space report and of the change-password requests share (docs/security-reports.md, section 13): a fake of the
// server's report routes, the chain of a space whose member holds a role and grants, and the app opened on a vault with that space's
// logins.
import 'dart:async';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/security/space_reports.dart';
import 'package:kemlock/features/spaces/hidden_passwords.dart';
import 'package:kemlock/features/spaces/space_policies_provider.dart';
import 'package:kemlock/features/spaces/space_reports_source.dart';
import 'package:kemlock/features/spaces/space_types.dart';
import 'package:kemlock/models/login.dart';
import 'package:kemlock/models/payment_card.dart';
import 'package:kemlock/models/website_rule.dart';
import 'package:kemlock/platform/network.dart' show offlineProvider;
import 'package:kemlock/router.dart';
import 'package:kemlock_core/features/reports/change_password_requests.dart' show requestItemId;
import 'package:kemlock_core/features/spaces/space_report_store.dart';
import 'package:kemlock_core/features/sync/kemlock/km_api.dart' show KmError, KmProblem;
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmChangePasswordRequest;
import 'package:kemlock_core/models/space_report_meta.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';
import '../spaces/chain_kit.dart';

final space = uuid(0x5a);
final everyone = uuid(0xe0);
final finance = uuid(0xf1);
final alice = Person(1);
final bob = Person(2);

/// When the clock of the tests says it is, in Unix seconds.
const nowSeconds = 1792141200;

/// The server's id of the login [id] of the space.
String itemOf(String id) => requestItemId(id, space);

/// The chain of the space in which Bob is a confirmed [role] holding [grants], beside Alice, its Owner.
ChainBuilder chainOf({SpaceRole role = SpaceRole.member, Map<String, CollectionPermission> grants = const {}}) => ChainBuilder(space)
  ..create(alice, collection: everyone)
  ..collection(alice, finance)
  // Grants decide hidden passwords and the role never exempts (core's contract §13.1): an Owner or Admin with no grant would have
  // every password hidden, so one invited here with none named reads the everyone collection
  ..invite(alice, bob, role: role, grants: grants.isEmpty && role != SpaceRole.member ? {everyone: CollectionPermission.edit} : grants)
  ..confirm(alice, bob);

/// A login of the space with [id], on [site], whose password is [password].
Login spaceLogin(String id, String site, {String password = 'summer2024', int? passwordChangedAt, List<WebsiteRule>? uris}) => Login(
  id: id,
  name: 'Login $id',
  username: 'ada',
  password: password,
  websites: uris == null ? [site] : null,
  uris: uris,
  passwordChangedAt: passwordChangedAt,
  addedAt: 1792141200000,
  spaceId: space,
);

/// The server's report routes for one space, and a record of what was asked: `read`, `edit`, `list`, `POST <item>` and
/// `DELETE <item>`, in order. The settings are held plain, with the optimistic retry of `editSpaceReportMeta` played out here: a write
/// that finds another manager's change reads again and applies the same change to it.
class FakeSpaceReports implements SpaceReportsSource {
  FakeSpaceReports({Iterable<KmChangePasswordRequest> requests = const []}) : requests = [...requests];

  /// The requests that stand on the server.
  final List<KmChangePasswordRequest> requests;

  /// The critical sites the server holds, and the revision they are at.
  SpaceReportMeta meta = SpaceReportMeta();
  int revision = 0;

  /// What was asked of the server, in order.
  final calls = <String>[];

  /// How many times a change was applied.
  int attempts = 0;

  /// Websites another manager marks after this phone's first read, so its first write is stale.
  List<String> rivals = [];

  /// The result of every write, instead of making it.
  SpaceReportMetaOutcome? outcome;

  /// What a read or a write throws.
  Object? readError;
  Object? writeError;

  /// Whether the list is under a replaced key that nobody can open, so a reset is allowed (and brings it back as an empty list).
  bool resettable = false;

  /// What asking for a password change throws.
  Object? requestError;

  /// The status of a `DELETE`: 403 throws.
  int deleteStatus = 204;

  /// When set, the list of requests is answered once it completes: a read that is on its way.
  Completer<void>? holdList;

  /// Thrown by the list of requests while set.
  Object? listError;

  @override
  Future<SpaceReportMetaRead> readReportMeta(String space) async {
    calls.add('read');
    if (readError case final error?) throw error;
    return (meta: meta, revision: revision, keyVersion: revision == 0 ? null : 1);
  }

  @override
  Future<SpaceReportMetaOutcome> editReportMeta(String space, SpaceReportMeta Function(SpaceReportMeta current) change) async {
    calls.add('edit');
    if (writeError case final error?) throw error;
    if (outcome case final fixed?) return fixed;
    for (var attempt = 0; attempt < defaultReportMetaAttempts; attempt++) {
      attempts++;
      final read = meta;
      final next = change(read);
      if (next == read) return SpaceReportMetaUnchanged(read);
      if (rivals.isNotEmpty) {
        for (final domain in rivals) {
          meta = meta.withSite(domain, now: 1);
        }
        rivals = [];
        revision++;
        continue;
      }
      meta = next;
      revision++;
      return SpaceReportMetaWritten(next, revision);
    }
    return const SpaceReportMetaContended();
  }

  @override
  Future<SpaceReportMetaOutcome> resetReportMeta(String space) async {
    calls.add('reset');
    if (writeError case final error?) throw error;
    if (outcome case final fixed?) return fixed;
    if (!resettable) return const SpaceReportMetaNotResettable();
    meta = SpaceReportMeta(changedAt: 1);
    revision++;
    resettable = false;
    readError = null;
    return SpaceReportMetaWritten(meta, revision);
  }

  @override
  Future<List<KmChangePasswordRequest>> changePasswordRequests(String space) async {
    calls.add('list');
    final answer = [...requests];
    await holdList?.future;
    if (listError case final error?) throw error;
    return answer;
  }

  @override
  Future<KmChangePasswordRequest> requestPasswordChange(String space, String itemId) async {
    calls.add('POST $itemId');
    if (requestError case final error?) throw error;
    for (final request in requests) {
      if (request.itemId == itemId) return request;
    }
    final made = KmChangePasswordRequest(itemId: itemId, requestedAt: nowSeconds - 100, requestedBy: bob.id);
    requests.add(made);
    return made;
  }

  @override
  Future<void> clearPasswordChange(String space, String itemId) async {
    calls.add('DELETE $itemId');
    if (deleteStatus == 403) throw const KmError(KmProblem.server, status: 403);
    requests.removeWhere((request) => request.itemId == itemId);
  }
}

/// The app opened on a vault holding [logins], with the space known as Bob's chain says, [reports] as the server, on [route], on a
/// screen tall enough for all of it. [collections] is the collection of each login.
Future<TestApp> openSpaceApp(
  WidgetTester tester, {
  required ChainBuilder chain,
  required List<Login> logins,
  required Map<String, String> collections,
  List<PaymentCard> cards = const [],
  FakeSpaceReports? reports,
  String route = '/vault/security',
  bool offline = false,

  /// Whether this phone compared the space's chain, which is what gives the account its rights over requests and reports.
  bool compared = true,
  List<Override> overrides = const [],
}) async {
  tester.view.physicalSize = const Size(800, 3600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final app = TestApp();
  await tester.runAsync(() async {
    final session = await app.createVault('pw');
    await app.vaultStore.saveLogins(logins, session);
    await app.vaultStore.saveCards(cards, session);
  });
  await app.pump(tester, overrides: [spaceReportsSourceProvider.overrideWithValue(reports), ...overrides]);
  await app.unlock(tester, 'pw');
  // What a run of the space reports once it verified and compared the chain
  final state = chain.state;
  if (compared) {
    app.container.read(spacePoliciesProvider.notifier)
      ..report(space, bob.id, state)
      ..name(space, 'Example Co');
  }
  app.container.read(hiddenPasswordsProvider.notifier).remember(space, SpaceHold(chain: state, account: bob.id, collections: collections));
  if (offline) app.container.read(offlineProvider.notifier).set(true);
  app.container.read(routerProvider).go(route);
  await tester.pumpAndSettle();
  return app;
}
