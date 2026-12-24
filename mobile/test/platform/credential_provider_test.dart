// Android offers a provider only for the types its set-up names, spelled as androidx.credentials spells them.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the passkey provider claims passkeys and passwords by the names Android asks for', () {
    final xml = File('android/app/src/main/res/xml/credential_provider.xml').readAsStringSync();

    expect(
      [for (final match in RegExp('<capability name="([^"]+)"').allMatches(xml)) match[1]],
      // PublicKeyCredential.TYPE_PUBLIC_KEY_CREDENTIAL and PasswordCredential.TYPE_PASSWORD_CREDENTIAL
      ['androidx.credentials.TYPE_PUBLIC_KEY_CREDENTIAL', 'android.credentials.TYPE_PASSWORD_CREDENTIAL'],
    );
  });

  test('the service is bound only by Android and found by its action', () {
    final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();

    expect(manifest, contains('android:permission="android.permission.BIND_CREDENTIAL_PROVIDER_SERVICE"'));
    expect(manifest, contains('<action android:name="android.service.credentials.CredentialProviderService" />'));
    expect(manifest, contains('android:name="android.credentials.provider"'));
  });
}
