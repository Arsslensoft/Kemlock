# Add UnifiedPush on Android

## Why

Kemlock Server now sends pushes itself (kemlock-server 05a71bb): APNs to iPhones, and an empty
Web Push (RFC 8030) `POST` to a UnifiedPush endpoint for Android. The owner ruled out Firebase on
2026-11-22, so Android has had no push at all: it syncs on its schedule and over `/kem/v1/live`
while the app is open. UnifiedPush lets a phone get "sync now" from the person's own distributor
(ntfy, NextPush, Sunup, ...) with no Google service.

## What changes

1. **A small Flutter plugin, `packages/unified_push`**, like `credential_transfer`: Kotlin on
   Android only, around the UnifiedPush Android connector (`org.unifiedpush.android:connector`,
   Apache-2.0, on Maven Central, no Google dependency). No pub.dev plugin: the app already keeps
   its own push channel on iOS (`ios/Runner/PushChannel.swift`), and this keeps the dependency to
   one audited library. It:
   - lists the installed distributors and registers with the one in use (the connector's saved
     choice, else the only one, else asks the person to pick, once);
   - reports the endpoint (`onNewEndpoint`), its loss (`onUnregistered`) and a failed registration;
   - reads each message (`readPush`): a sync, or a sign-in request (see "Sign-in requests" below).
     The service (`KemlockPushService`) forwards it to Dart when the Flutter engine is attached.
     Without an engine a sync is dropped: a closed app has a locked vault and nothing to sync with,
     so it syncs at the next open or on its schedule, the same as an iPhone;
   - keeps the endpoint and its Web Push keys in the app's private preferences (`EndpointStore`) so
     one that arrives while Dart is not running is still there at the next open.
2. **`kemlock_ports`**: `PushTokens.token()` becomes `pushToken()` returning `(kind, token)`, so
   the caller stops assuming `apns`. iOS keeps `apns`; Android gives `unifiedpush` and the
   endpoint URL. `available` is true on Android when a distributor is installed.
3. **Both Android builds get it**, the store build and the free (F-Droid) build: UnifiedPush is
   free software and is what F-Droid apps use. `parts_free` stops returning `NoPushTokens` on
   Android.
4. **`kemlock_push.dart`** sends the kind it is given. A new endpoint registers again at once
   (`POST /kem/v1/devices/push-token`); `onUnregistered` and the push switch turned off send
   `DELETE`.
5. **The push switch** (Sync settings): with no distributor installed, it says so and links to
   the UnifiedPush page that lists distributors, instead of turning on. With several, it names the
   one in use and lets the person change it.
6. **Kemlock-core**: `km_auth_api.dart`'s comments name `apns` and `unifiedpush` (not `fcm`). That
   change is on the kemlock-core branch `docs/push-kinds` (4981e30); the app's pin moves once it is
   on Kemlock-core's main.

## Sign-in requests

A device that asks to sign in shows a notification on a locked phone. No distributor may learn that
someone is signing in, so the type travels only inside a Web Push encrypted body (RFC 8291,
`aes128gcm`):

- The connector makes the keys. The app sends the endpoint's `p256dh` and `auth` with it to
  `POST /kem/v1/devices/push-token`, and again when they change. An update of the app sends them
  once. A server from before this refuses the two members, so the app then sends the endpoint alone.
- The server encrypts `{"type":"sync"}` or `{"type":"approval","exp":<unix seconds>}`, padded to one
  length, with the same headers for both.
- Only a message the connector decrypted can be a sign-in request. Anything else is a sync. A request
  past `exp` is ignored.
- With no Flutter engine, Kotlin raises the notice (`ApprovalRequestNotice`): the channel and id of
  `PluginApprovalNotice`, fixed text in the language chosen in the app, private on the lock screen,
  and a tap opens the app. The app takes it back when the vault opens.
- The app asks for the notification permission once it has a push token. Without it nothing shows.
- A phone with push turned off is unregistered and gets nothing.

Limits: an iPhone shows the notification only while the app is still in the background, not once iOS
has closed it or it was swiped away, and iOS may hold a background push back. Through the relay an
iPhone shows none. An app from before this gets an empty body and syncs.

## What the server needs (already true)

The endpoint must be `https` on port 443 or 8443 (ntfy.sh and most hosted distributors are). A
distributor on the server's own network needs `KEMLOCK_UNIFIEDPUSH_ALLOW_PRIVATE=true` on the
server. At most 20 UnifiedPush endpoints per account.

## Tests

- Dart: `kemlock_push` with a fake `PushTokens` for both kinds; re-registering on a new endpoint;
  `DELETE` on unregister and on the switch; the switch's no-distributor and several-distributor
  states (widget tests).
- Kotlin: `EndpointStore` (the kept endpoint, its loss with the distributor, and a change of
  distributor under way) and `readPush` as plain JVM unit tests; the plugin, the service and the
  native notice need Android and are checked by hand.
- Manual, on a phone with ntfy: register, see the endpoint on the server, change an item on
  another device, the open phone syncs; with the app closed a sync does nothing until the next open
  or schedule, and a sign-in request from another device raises the notification.

## Not in this change

- iOS: unchanged. It already reads the `type` the server sends beside `aps`.
