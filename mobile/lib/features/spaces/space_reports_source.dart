// What the space report asks of Kemlock Server for a space (docs/security-reports.md, section 12): the report settings the space's
// managers keep sealed under its space key (the critical sites), and the change-password requests. The report itself is worked out
// on the phone from the space's items and needs none of this.
//
// [KmServerSpaces] is the source of a signed-in vault: it opens the space key for one request at a time and wipes it, as every
// other call of the Spaces sheet does. A screen reads it through `spaceReportsSourceProvider`, and a test gives a fake.
library;

import 'package:kemlock_core/features/spaces/space_report_store.dart';
import 'package:kemlock_core/features/sync/kemlock/km_space_reports_api.dart' show KmChangePasswordRequest;
import 'package:kemlock_core/models/space_report_meta.dart';

/// The route of a space's report.
String spaceReportPath(String space) => '/vault/security/space/$space';

/// The space report's calls on one server, for any space of the account.
abstract interface class SpaceReportsSource {
  /// The report settings of [space]: none yet reads as an empty [SpaceReportMeta] at revision 0. Throws [SpaceReportKeyMissing] when
  /// this phone holds no key of the version the blob is under, a `KmError` when the server can't be reached or refuses, and what
  /// opening the blob throws when it isn't one this version reads.
  Future<SpaceReportMetaRead> readReportMeta(String space);

  /// Changes the report settings of [space] by [change], a function of the settings as they stand, under optimistic concurrency
  /// (`editSpaceReportMeta`). Only an Owner or Admin may write: anyone else gets the server's `403` as a `KmError`.
  Future<SpaceReportMetaOutcome> editReportMeta(String space, SpaceReportMeta Function(SpaceReportMeta current) change);

  /// The change-password requests the account can see in [space], oldest first.
  Future<List<KmChangePasswordRequest>> changePasswordRequests(String space);

  /// Asks the editors of the item [itemId] (the server's id of it) to change its password.
  Future<KmChangePasswordRequest> requestPasswordChange(String space, String itemId);

  /// Takes the request for the item [itemId] back, as an editor does once the password is changed. A success whether or not a
  /// request stood.
  Future<void> clearPasswordChange(String space, String itemId);
}
