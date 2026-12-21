# Kemlock privacy policy

Last updated: 21 December 2026

This policy covers the Kemlock app for Android and iOS, in every build: Google Play, the App Store,
F-Droid and the releases on GitHub. Kemlock is free and open source software, made by Arsslen Idadi.

## In short

Kemlock collects nothing about you. There is no Kemlock account, no Kemlock cloud, no analytics, no
crash reports and no ads. The app sends nothing to its developer. Your vault is kept on your device,
encrypted with your master password, and nobody else can read it, including us.

## What stays on your device

Everything you put in Kemlock (codes, logins, passkeys, recovery codes, keys, notes, files and
settings) is stored on your device, encrypted with ML-KEM-1024 and AES-256-GCM under your master
password. We never receive a copy of it, of your master password, or of any key that opens it.

The camera, photos, Face ID or fingerprint, NFC and the local network are used only on the device, for
what you ask: scanning a QR code, reading a picture you pick, unlocking, talking to a security key you
hold to the phone, or reaching your own sync server at home.

## When Kemlock goes online, and to whom

Kemlock talks to other services only for the features below. In offline mode it makes no network
request at all. Each service sees what any website sees when it is visited: your IP address and the
request itself, and its own privacy policy applies.

- **Sync, sharing and backups** go only to the WebDAV folder or the Kemlock Server that you enter.
  The vault is encrypted on your device before it is sent. Whoever runs that server (you, or someone
  you chose) is responsible for it; we do not run one for you.
- **Push notifications** for a Kemlock Server, if you turn them on, go through Apple's push service on
  iOS, or the UnifiedPush distributor you pick on Android. They carry no vault content.
- **Breach alerts and the password leak check**, which are off until you turn them on, use Have I Been
  Pwned. The leak check sends the first five characters of a hash of the password being checked, never
  the password.
- **The security report** downloads public lists: the breach list from Have I Been Pwned, and the lists
  of sites that support two-factor codes and passkeys from 2fa.directory. Nothing from your vault is
  sent.
- **Email aliases**, if you connect an alias service (such as SimpleLogin, addy.io, Firefox Relay,
  DuckDuckGo, Fastmail or Forward Email) with your own API key, are made by that service.
- **Finding someone's OpenPGP key by email** asks the domain of that email address, then
  keys.openpgp.org after you agree.
- **Links you open**, such as a site's page for changing a password, open in your browser.

## What we share or sell

Nothing. We have no data about you to share or sell.

## Children

Kemlock is not aimed at children and collects nothing from anyone, children included.

## Deleting your data

Your data is on your device and on the servers you chose. Deleting a vault in the app, or uninstalling
it, removes it from the device. To remove a synced copy, delete it in the app or on your own server.

## Changes

If this policy changes, the new version is published at this address with a new date, and its history
is kept in the repository.

## Contact

Questions about this policy: contact@arsslensoft.com, or an issue at
https://github.com/Arsslensoft/Kemlock/issues.
