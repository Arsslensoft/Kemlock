# Klavidor privacy policy

Last updated: 22 December 2026

This policy covers the Klavidor app for Android and iOS, in every build: Google Play, the App Store,
F-Droid and the releases on GitHub. Klavidor is free and open source software, made by Arsslen Idadi.

## In short

Klavidor's developer collects nothing about you. There is no Klavidor cloud, no analytics, no crash
reports and no ads, and the app sends nothing to its developer. You need no account to use it: one
exists only if you create it on, or sign in to, a Klavidor Server that you or someone you chose runs.
Your vault is kept on your device, encrypted with your master password, and nobody else can read it,
including us.

## What stays on your device

Everything you put in Klavidor (codes, logins, passkeys, recovery codes, keys, notes, files and
settings) is stored on your device, encrypted with ML-KEM-1024 and AES-256-GCM under your master
password. We never receive a copy of it, of your master password, or of any key that opens it.

If your phone backs itself up, the backup can hold a copy of the encrypted vault and of the app's
settings. On Android 9 and later, the cloud backup gets them only when it is end-to-end encrypted,
and attached files are left out. On an iPhone, iCloud Backup and backups to a computer hold the
attached files too. The vault in a backup stays encrypted under your master password, and we have no
access to your backups.

The camera, photos, Face ID or fingerprint, NFC and the local network are used only on the device, for
what you ask: scanning a QR code, reading a picture you pick, unlocking, talking to a security key you
hold to the phone, or reaching your own sync server at home.

## When Klavidor goes online, and to whom

Klavidor goes online only for the features below. In offline mode the app makes no network request at
all, and a link you tap asks first. Each service sees what any website sees when it is visited: your
IP address and the request itself, and its own privacy policy applies.

- **Sync, sharing, Sends and backups** go only to the WebDAV folder or the Klavidor Server that you
  enter, and to the copies of that server that it lists. What is in your vault is encrypted on your
  device before it is sent. A WebDAV server also gets the sign-in you gave for it. Whoever runs the
  server (you, or someone you chose) is responsible for it; we do not run one for you.
- **A Klavidor Server account** holds your email address, your name if you give one, the names of your
  devices ("Klavidor on iPhone" or "Klavidor on Android"), the email addresses of the people you invite,
  share with or name as emergency contacts, and for each encrypted item its kind, size and dates.
  Your master password is never sent. If you turn on duplicate matching, which is off by default, the
  app also sends keyed fingerprints of your logins, from which the server can't read a site, a name or
  a password.
- **Signing in with single sign-on or a passkey** opens the server's page, and your identity
  provider's, in a browser window.
- **Opening a Send link** asks the server named in the link.
- **Moving from Vaultwarden**, if you synced with it in an earlier version, reads your old vault from
  that server.
- **Push notifications** from a Klavidor Server are on until you turn them off in the sync settings.
  They go through Apple's push service on an iPhone, or through the UnifiedPush app you install on
  Android, or through a relay the server's operator chose. They carry no vault content.
- **The exposed password check**, off until you turn it on, asks Have I Been Pwned about the passwords
  of your logins and about new master passwords. It sends the first five characters of a hash of each,
  never a password.
- **Updates of the security report's lists**, off until you turn them on, download the public list of
  breaches from Have I Been Pwned and the lists of sites that support two-factor codes and passkeys
  from 2fa.directory. Nothing from your vault is sent.
- **Checking your account's email for breaches**, only when you tap "Check my email", sends that
  address to your Klavidor Server, which asks Have I Been Pwned about it. The server keeps nothing of
  the lookup.
- **Email aliases**, if you connect an alias service (SimpleLogin, addy.io, Firefox Relay, DuckDuckGo,
  Fastmail or Forward Email) with your own API key, are made by that service. It gets the key and,
  except DuckDuckGo, the domain of the website the alias is for.
- **Finding someone's OpenPGP key by email** asks the domain of that email address, then
  keys.openpgp.org after you agree.
- **Apps that ask to sign in (Android).** When another app asks Klavidor to fill a login or use a
  passkey, Klavidor may download the website's public list of its apps (`assetlinks.json`), so that
  website sees your IP address. For filling, it asks only websites you have a login for whose name
  resembles the app's.
- **Links you open**, such as a site's page for changing a password, open in your browser.

## What we share or sell

Nothing. We have no data about you to share or sell.

## Children

Klavidor is not aimed at children and collects nothing from anyone, children included.

## Deleting your data

Your data is on your device and on the servers you chose. Deleting a vault in the app, or uninstalling
it, removes it from the device. Copies elsewhere stay until you delete them: exports you made, synced
copies, your phone's backups, and your Klavidor Server account, which you can delete in the app or ask
the server's operator to erase.

## Changes

If this policy changes, the new version is published at this address with a new date, and its history
is kept in the repository.

## Contact

Questions about this policy: contact@arsslensoft.com, or an issue at
https://github.com/Arsslensoft/Klavidor/issues.
