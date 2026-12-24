@TestOn('vm')
library;

// The app was renamed, and these names were not: installed phones have data, keys and system settings stored under them,
// and servers, browsers and other apps expect them. A new app id is a new app with an empty vault, and a new key name or
// encryption label leaves what is stored unreadable. A failure here means a search and replace reached one of them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/autofill/form_inbox.dart' show cardInboxInfo, identityInboxInfo;
import 'package:kemlock/features/logins/login_inbox.dart' show loginInboxInfo;
import 'package:kemlock/features/passkeys/passkey_inbox.dart' show inboxInfo;
import 'package:kemlock/features/settings/prefs.dart' show prefsKey;
import 'package:kemlock/features/spaces/kept_space_names.dart' show keySpaceNames;
import 'package:kemlock/features/sync/account/kemlock_secret_keys.dart' show keyKemlockSecretKeys;
import 'package:kemlock/features/sync/kemlock/km_webauthn_create.dart' show kmConnectorCallback;
import 'package:kemlock/platform/reminders.dart' show PluginApprovalNotice, PluginReminders;
import 'package:kemlock/security_key/hmac_secret.dart' show vaultUnlockRpId;

void main() {
  // The old name, put together here so that replacing the word in the repository doesn't rewrite what is expected
  final lower = ['kem', 'lock'].join();
  final upper = ['Kem', 'lock'].join();
  const androidId = 'com.arsslensoft.klavidor';

  /// That each of [expected] still stands in the file at [path], from `mobile/`.
  void holds(String path, List<String> expected) {
    final text = File(path).readAsStringSync();
    for (final frozen in expected) {
      expect(text, contains(frozen), reason: path);
    }
  }

  test('the names the app’s data is stored under', () {
    expect(prefsKey, 'backmycodes_prefs');
    expect(keySpaceNames, 'backmycodes_space_names');
    expect(keyKemlockSecretKeys, 'backmycodes_${lower}_secret_keys');
    holds('lib/core/storage/preferences_backend.dart', ["_group = 'CapacitorStorage';"]);
    holds('lib/platform/pinned_http.dart', ["_key = 'backmycodes_cert_pins::phone';"]);
    holds('lib/features/spaces/km_server_spaces.dart', ["'backmycodes_${lower}_space_\$space'"]);
    holds('lib/features/sync/account/${lower}_secret_keys.dart', ["'backmycodes_${lower}_pins'"]);
  });

  test('the encryption labels', () {
    expect(vaultUnlockRpId, '$lower:vault-unlock');
    expect(inboxInfo, '$lower-passkey-inbox-v1');
    expect(loginInboxInfo, '$lower-login-inbox-v1');
    expect(cardInboxInfo, '$lower-card-inbox-v1');
    expect(identityInboxInfo, '$lower-identity-inbox-v1');
    // The native side seals what the app opens, each with a label of its own
    final kotlin = 'android/app/src/main/kotlin/com/$lower/app';
    holds('$kotlin/passkeys/Inbox.kt', ['INFO = "$lower-passkey-inbox-v1"']);
    holds('$kotlin/passwords/LoginInbox.kt', ['INFO = "$lower-login-inbox-v1"']);
    holds('$kotlin/autofill/FormSave.kt', ['CARD_INFO = "$lower-card-inbox-v1"', 'IDENTITY_INFO = "$lower-identity-inbox-v1"']);
    holds('ios/Shared/PasskeyInbox.swift', ['Data("$lower-passkey-inbox-v1".utf8)', 'Data("$lower-login-inbox-v1".utf8)']);
  });

  test('the sign-in callback, the device types and the notification channels', () {
    expect(kmConnectorCallback, '$lower://sso');
    holds('android/app/src/main/AndroidManifest.xml', ['android:scheme="$lower" android:host="sso"']);
    holds('android/app/src/main/kotlin/com/$lower/app/browserauth/BrowserAuthChannel.kt', ['SCHEME = "$lower"']);
    holds('ios/Runner/BrowserAuthChannel.swift', ['static let scheme = "$lower"']);
    holds('ios/Shared/SharedItemFile.swift', ['static let scheme = "$lower"']);
    holds('lib/features/sync/kemlock_flow.dart', ["'$lower-ios' : '$lower-android'"]);
    expect(PluginReminders.channelId, 'key_reminders');
    expect(PluginReminders.alertChannelId, 'security_alerts');
    expect(PluginApprovalNotice.channelId, 'approval_requests');
    holds('packages/unified_push/android/src/main/kotlin/com/$lower/unified_push/ApprovalRequestNotice.kt', [
      'CHANNEL = "approval_requests"',
    ]);
  });

  test('F-Droid’s recipe and the release build use Android’s app id', () {
    holds('tool/fdroid/$androidId.yml', ['/home/vagrant/build/$androidId,']);
    holds('tool/release/build.sh', ['src=/home/vagrant/build/$androidId\n']);
  });

  test('Android’s app id, services, keys and preference files', () {
    const manifest = 'android/app/src/main/AndroidManifest.xml';
    final kotlin = 'android/app/src/main/kotlin/com/$lower/app';
    // The id is the new name's since 0.2.1, before the app was public. The Kotlin package kept the old one, and the
    // class names the system stores begin with it.
    holds('android/app/build.gradle.kts', ['applicationId = "$androidId"', 'namespace = "com.$lower.app"']);
    for (final settings in ['autofill_service', 'credential_provider']) {
      holds('android/app/src/main/res/xml/$settings.xml', ['android:settingsActivity="com.$lower.app.MainActivity"']);
    }
    // The system keeps the person's choice of autofill, passkey, mail and push service by these class names
    holds(manifest, [
      'android:name=".autofill.${upper}AutofillService"',
      'android:name=".passkeys.${upper}CredentialService"',
      'android:name=".pgp.${upper}PgpService"',
    ]);
    holds('packages/unified_push/android/src/main/AndroidManifest.xml', ['android:name="com.$lower.unified_push.${upper}PushService"']);
    holds('$kotlin/autofill/AutofillKey.kt', [
      'ALIAS = "${lower}_autofill_v2"',
      'LEGACY_ALIAS = "${lower}_autofill"',
      'INFO = "$lower-autofill-v2"',
    ]);
    holds('$kotlin/devicekeys/DeviceKeyChannel.kt', ['PREFIX = "${lower}_device_"']);
    holds('$kotlin/unlock/UnlockKeyChannel.kt', ['PREFIX = "${lower}_unlock_"', 'CONFIRM_ALIAS = "${lower}_owner_confirm"']);
    holds('$kotlin/passwords/GeneratedPasswords.kt', [
      'PREFERENCES = "${lower}_generated_passwords"',
      'GENERATOR_PREFERENCES = "${lower}_password_generator"',
    ]);
    holds('packages/unified_push/android/src/main/kotlin/com/$lower/unified_push/EndpointStore.kt', ['FILE = "${lower}_unified_push"']);
    holds('packages/credential_transfer/android/src/main/kotlin/com/$lower/credential_transfer/PreferencesNonceStore.kt', [
      'FILE = "${lower}_credential_export"',
    ]);
  });

  test('iOS’s bundle ids, app group and keychain names', () {
    final id = 'com.arsslensoft.$lower';
    final project = File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(
      {for (final match in RegExp('PRODUCT_BUNDLE_IDENTIFIER = ([^;]+);').allMatches(project)) match.group(1)},
      {id, '$id.autofill', '$id.share', '$id.RunnerTests'},
    );
    for (final entitlements in ['Runner/Runner', 'AutoFill/AutoFill', 'Share/Share']) {
      holds('ios/$entitlements.entitlements', ['<string>group.$id</string>']);
    }
    holds('ios/Shared/AutofillStore.swift', ['appGroup = "group.$id"']);
    holds('ios/Shared/SharedItemFile.swift', ['appGroup = "group.$id"']);
    for (final target in ['Runner', 'AutoFill']) {
      holds('ios/$target/Info.plist', ['<key>${upper}KeychainGroup</key>', '$id.shared</string>']);
      holds('ios/$target/$target.entitlements', ['<string>\$(AppIdentifierPrefix)$id.shared</string>']);
    }
    holds('ios/Shared/AutofillKey.swift', ['Data("com.$lower.app.autofill.key".utf8)']);
    holds('ios/Runner/UnlockKeyChannel.swift', ['service = "com.$lower.app.unlock"']);
    holds('ios/Runner/DeviceKeyChannel.swift', ['prefix = "com.$lower.app.devicekey."']);
    holds('ios/Shared/IdentitySync.swift', ['migrationKey = "$lower.identities.noExactNoPicks"']);
  });
}
