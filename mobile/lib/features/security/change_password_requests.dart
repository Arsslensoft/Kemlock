// The change-password requests of the spaces the account is in (docs/security-reports.md, section 13.5): a manager asks the editors of
// a login to change its password, the server keeps `{itemId, requestedAt, requestedBy}` and nothing else, and the editors' phones show
// a banner on the login while the request stands.
//
// The requests are read from the server after every sync and when a space is opened, and are kept in memory only: they go with the
// vault's session. While offline mode is on no call is made, and what was read stays as it was. A request is taken back by the
// phone that sees it done, which sends the `DELETE` itself:
//
// - when an edit saved a new password for the login (`requestsClearedByEdit`), as the editor's phone does the moment it saves, and
// - as a fallback, after a read, when the login's `passwordChangedAt` is later than the request (`requestsClearedByDate`), which
//   catches a `DELETE` a phone missed.
//
// A phone that may not take a request back (`403`) leaves it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kemlock_core/features/reports/change_password_requests.dart';
import 'package:kemlock_core/features/reports/space_report_access.dart' show canManageCollection, isSpaceAdmin;
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmChangePasswordRequest, KmSpaceHomeOnly;

import '../../models/login.dart';
import '../../platform/network.dart' show offlineProvider;
import '../../vault/vault_controller.dart';
import '../spaces/hidden_passwords.dart';
import '../spaces/space_policies.dart' show SpacePolicies, SpacePolicyHold;
import '../spaces/space_policies_provider.dart';
import '../spaces/space_reports_source.dart';
import '../spaces/space_scope.dart' show serverSpaceUuidOrNull;
import '../spaces/space_state.dart';
import '../sync/kemlock/km_api.dart' show KmError, KmProblem;
import 'space_reports.dart';

/// The verified chain of the space [login] belongs to, with its collections, or null when this phone holds none of it.
SpaceHold? spaceHoldOf(HiddenPasswords hidden, Login login) {
  final space = login.spaceId;
  if (space == null || space.isEmpty) return null;
  if (hidden.spaces[space] case final hold?) return hold;
  final uuid = serverSpaceUuidOrNull(space);
  return uuid == null ? null : hidden.spaces[uuid];
}

/// The account's place in the space [login] belongs to, as this phone verified and compared its chain, or null: a space whose chain
/// wasn't compared, or that doesn't show the account a confirmed member, gives no right here. Unlike the holds of hidden passwords,
/// which fail closed, these are the chains that give rights, and they go when the vault locks or another one opens.
SpacePolicyHold? comparedHoldOf(SpacePolicies policies, Login login) {
  final space = spaceUuidOf(login);
  final held = space == null ? null : policies.spaces[space];
  return held != null && held.applies ? held : null;
}

/// Whether the account may ask the editors of [login] to change its password: it manages the login's collection, or is an Owner or
/// Admin of its space. The server decides again.
bool mayAskPasswordChange(SpacePolicies policies, HiddenPasswords hidden, Login login) {
  final held = comparedHoldOf(policies, login);
  return held != null && canManageCollection(held.chain, held.account, spaceHoldOf(hidden, login)?.collections[login.id]);
}

/// Whether the account edits [login], a login of a space it is a confirmed member of: the members a request is shown to.
bool mayEditRequestedLogin(SpacePolicies policies, HiddenPasswords hidden, Login login) =>
    comparedHoldOf(policies, login) != null && hidden.canEdit(login);

/// Whether the account may take a request on [login] back: it may ask for one, or edit the login.
bool mayClearPasswordRequest(SpacePolicies policies, HiddenPasswords hidden, Login login) =>
    mayEditRequestedLogin(policies, hidden, login) || mayAskPasswordChange(policies, hidden, login);

/// Whether the account may hold requests in [chain] at all: an Owner or Admin, or a member with edit on a collection. A member who can
/// only view has no use for them.
bool mayHoldRequests(SpaceState chain, String account) =>
    isSpaceAdmin(chain, account) || chain.collections.keys.any((collection) => chain.accessOf(account, collection)?.edit ?? false);

/// The requests that stand, by the space's UUID.
class ChangeRequests {
  const ChangeRequests([this.bySpace = const {}]);

  final Map<String, List<KmChangePasswordRequest>> bySpace;

  bool get isEmpty => bySpace.values.every((requests) => requests.isEmpty);

  /// The request that stands on [login], or null.
  KmChangePasswordRequest? of(Login login) {
    if (isEmpty) return null;
    final space = spaceUuidOf(login);
    final requests = space == null ? null : bySpace[space];
    if (space == null || requests == null) return null;
    final item = requestItemId(login.id, space);
    for (final request in requests) {
      if (request.itemId.toLowerCase() == item) return request;
    }
    return null;
  }

  /// The ids of the logins among [logins] a request stands on.
  Set<String> requestedIds(Iterable<Login> logins) {
    if (isEmpty) return const {};
    return {
      for (final login in logins)
        if (of(login) != null) login.id,
    };
  }

  ChangeRequests withSpace(String space, List<KmChangePasswordRequest> requests) => ChangeRequests({...bySpace, space: requests});

  ChangeRequests withRequest(String space, KmChangePasswordRequest request) => withSpace(space, [
    for (final other in bySpace[space] ?? const <KmChangePasswordRequest>[])
      if (other.itemId.toLowerCase() != request.itemId.toLowerCase()) other,
    request,
  ]);

  ChangeRequests without(String space, String itemId) => withSpace(space, [
    for (final other in bySpace[space] ?? const <KmChangePasswordRequest>[])
      if (other.itemId.toLowerCase() != itemId.toLowerCase()) other,
  ]);
}

/// How asking for a change ended.
enum PasswordRequestResult { sent, offline, forbidden, failed, homeOnly }

/// How a request ended, and, when the space's report data is kept on its home server, the server's name if the replica said it.
typedef PasswordRequestOutcome = ({PasswordRequestResult result, String? homeServer});

/// Keeps the requests, reads them after a sync and takes the ones that are done back.
class ChangePasswordRequestsNotifier extends Notifier<ChangeRequests> {
  @override
  ChangeRequests build() {
    // Another vault, or the same one opened again, starts with none. A password change or a key replacement installs a new session of
    // the open vault, and keeps what was read: a response that was on its way meanwhile is dropped (`_current`)
    ref.watch(vaultControllerProvider.select((state) => (open: state.isUnlocked, vault: state.vault.id)));
    _read.clear();
    ref.listen(vaultControllerProvider.select((state) => state.logins), (previous, next) {
      if (previous != null) unawaited(_clearedByEdit(previous, next));
    });
    return const ChangeRequests();
  }

  /// Whether [session], the one that was open when a call began, is the open one still. A notifier survives a rebuild, so `ref.mounted`
  /// says nothing about it: a response that comes after the vault locked, or another one opened, belongs to a session that is gone.
  bool _current(Object? session) => ref.mounted && session != null && identical(ref.read(vaultControllerProvider).session, session);

  /// The server, unless offline mode is on or the vault has no Klavidor Server.
  SpaceReportsSource? get _source => ref.read(offlineProvider) ? null : ref.read(spaceReportsSourceProvider);

  /// Reads the requests of every space the account may hold some in: after each sync. A new request is a change to its space, so
  /// the [unchanged] ones, which the sync had no reason to read, are left out once this phone has read their requests.
  Future<void> refreshAll({Set<String> unchanged = const {}}) async {
    if (_refreshing) {
      _unchanged = _again ? _unchanged.intersection(unchanged) : unchanged;
      _again = true;
      return;
    }
    _refreshing = true;
    _unchanged = unchanged;
    try {
      do {
        _again = false;
        _read.removeWhere((space) => !_unchanged.contains(space));
        await _refreshAll();
      } while (_again);
    } finally {
      _refreshing = false;
    }
  }

  var _refreshing = false;
  var _again = false;

  /// What [refreshAll] was told, for all its calls since the read under way began.
  var _unchanged = const <String>{};

  /// The spaces whose requests were read, with no change to the space since.
  final _read = <String>{};

  Future<void> _refreshAll() async {
    final spaces = [
      for (final MapEntry(:key, :value) in ref.read(spacePoliciesProvider).spaces.entries)
        if (!_read.contains(key) && value.applies && mayHoldRequests(value.chain, value.account)) key,
    ];
    for (final space in spaces) {
      // The rest would be refused as well, and count against what the server lets this phone ask in a minute
      if (!await refresh(space)) return;
    }
  }

  /// Reads the requests of [space], keeps them, and takes back the ones whose login's password was changed after they were made. A
  /// server that can't be reached leaves what was read before. False when it can't be reached, or was asked too often.
  Future<bool> refresh(String space) async {
    final source = _source;
    final session = ref.read(vaultControllerProvider).session;
    if (source == null) return true;
    final List<KmChangePasswordRequest> requests;
    try {
      requests = await source.changePasswordRequests(space);
    } on KmError catch (e) {
      return e.problem != KmProblem.rateLimited && e.problem != KmProblem.network;
    } catch (_) {
      return true;
    }
    if (!_current(session)) return true;
    _read.add(space);
    state = state.withSpace(space, requests);
    final policies = ref.read(spacePoliciesProvider);
    final hidden = ref.read(hiddenPasswordsProvider);
    final logins = [
      for (final login in ref.read(vaultControllerProvider).logins)
        if (spaceUuidOf(login) == space && mayClearPasswordRequest(policies, hidden, login)) login,
    ];
    for (final request in requestsClearedByDate(requests: requests, logins: logins, space: space)) {
      await _clear(source, space, request.itemId, session);
    }
    return true;
  }

  /// Asks the editors of [login] to change its password.
  Future<PasswordRequestOutcome> request(Login login) async {
    PasswordRequestOutcome ended(PasswordRequestResult result, [String? homeServer]) => (result: result, homeServer: homeServer);
    if (ref.read(offlineProvider)) return ended(PasswordRequestResult.offline);
    final space = spaceUuidOf(login);
    final source = _source;
    final session = ref.read(vaultControllerProvider).session;
    if (space == null || source == null) return ended(PasswordRequestResult.failed);
    try {
      final made = await source.requestPasswordChange(space, requestItemId(login.id, space));
      if (_current(session)) state = state.withRequest(space, made);
      return ended(PasswordRequestResult.sent);
    } on KmSpaceHomeOnly catch (e) {
      return ended(PasswordRequestResult.homeOnly, e.homeServer);
    } on KmError catch (e) {
      return ended(e.status == 403 ? PasswordRequestResult.forbidden : PasswordRequestResult.failed);
    } catch (_) {
      return ended(PasswordRequestResult.failed);
    }
  }

  /// Sends the `DELETE` of the request on [itemId], and forgets it once the server took it. A phone that may not (a `403`), or can't
  /// reach the server, leaves it for the next read.
  Future<void> _clear(SpaceReportsSource source, String space, String itemId, Object? session) async {
    try {
      await source.clearPasswordChange(space, itemId);
    } catch (_) {
      return;
    }
    if (_current(session)) state = state.without(space, itemId);
  }

  /// The edits that changed a password of a login a request stands on: each takes its request back (`requestsClearedByEdit`).
  Future<void> _clearedByEdit(List<Login> before, List<Login> after) async {
    if (state.isEmpty) return;
    final source = _source;
    final session = ref.read(vaultControllerProvider).session;
    if (source == null) return;
    final earlier = {for (final login in before) login.id: login};
    final policies = ref.read(spacePoliciesProvider);
    final hidden = ref.read(hiddenPasswordsProvider);
    for (final login in after) {
      final space = spaceUuidOf(login);
      final requests = space == null ? null : state.bySpace[space];
      if (space == null || requests == null || requests.isEmpty || !mayClearPasswordRequest(policies, hidden, login)) continue;
      for (final request in requestsClearedByEdit(requests: requests, before: earlier[login.id], after: login, space: space)) {
        await _clear(source, space, request.itemId, session);
      }
    }
  }
}

/// The requests that stand on the open vault's logins, in memory.
final changePasswordRequestsProvider = NotifierProvider<ChangePasswordRequestsNotifier, ChangeRequests>(ChangePasswordRequestsNotifier.new);
