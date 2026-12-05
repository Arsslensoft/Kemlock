# Moving off Vaultwarden sync

At its first sign-in to Kemlock Server's own API, a phone moves the vault's own entries from an old
Vaultwarden home or a WebDAV file into `kem1` items, and loses none of them on the way. The move is
one-way and read-only on the old store: it never writes to, trashes or deletes anything there, and it
leaves the old store as it is.

## Why

Kemlock no longer syncs with Vaultwarden, and Kemlock Server has no Bitwarden API: it serves only its
own Kemlock API (`/kem/v1`), which carries every Kemlock kind as a `kem1` item, logins and accounts on
a security key included. A vault whose entries were kept in a Vaultwarden home, or in a WebDAV file,
still has to reach it without losing any of them. When someone first signs in to the Kemlock API
(`docs/plans/add-kemlock-server-sync.md`), the phone moves the vault's own entries from the old store
itself, and the old store is only read.

The server design's section "Moving a Kemlock user off Vaultwarden sync" set the first steps. The
owner then dropped Vaultwarden and Bitwarden sync, so there is no server-side move, no plain home
copy to keep in sync, and no closing of the old home.

## What changes

- **A move at the first Kemlock API sign-in.** The phone reads the old store once. For a
  Vaultwarden home it signs in to the old account (the master password and a second step typed in,
  or the personal API key), reads `/api/sync`, opens each item with Bitwarden's key schedule and
  downloads the attachments. It then writes each of the vault's own entries as a `kem1` item through
  `items:batch`. A UUID id stays the item id. Any other id, such as 0.1.0's `acc-1`, becomes the UUID
  that `crypto.md`'s "Legacy ids" gives, and the entry keeps its own id inside. It uploads every
  note's `KMA1` file, signs one manifest after the last batch, and reads the result back through
  `/kem/v1/sync`. It compares every id and every entry's hash with what it sent. Nothing is ever
  written to the old store.
- **Two sources:**
  - A Vaultwarden home, sealed or plain, on the server the vault was synced with.
  - A WebDAV personal vault. This goes beyond "Vaultwarden" in the title, since the server design
    moves WebDAV users the same way. The phone merges `backmycodes-sync.json` once and then stops
    writing it. The file, its `backmycodes-file-*` files and every space and invite stay exactly as
    they are, for phones that haven't moved. WebDAV spaces move in `docs/plans/add-server-spaces.md`.
- **The old store is left as it is.** After the check, a Vaultwarden home stays exactly as it was
  (`homeLeft`) and a WebDAV file stays exactly as it was (`fileLeft`). This phone stops using it.
  Nothing is written, trashed or deleted there; the person deletes the old home by hand if they want
  it gone.
- **The move resumes.** Its progress is kept, sealed, in the vault store, so a move that is killed,
  offline or refused picks up where it stopped. Ids are made on the client, so a batch is sent
  again unchanged.
- **Screens:**
  - Before anything is written, a screen says what moves and what stays.
  - While the move runs, progress is shown by step; afterwards, the result is shown with counts.
  - A vault whose entries were kept in a Vaultwarden home sees a line in Settings › Sync saying that
    signing in to a Kemlock Server moves them from it, since Kemlock no longer syncs with
    Vaultwarden. WebDAV sync stays off until then.
- **Staying on WebDAV.** WebDAV sync keeps writing what `mobile/test/fixtures/sync` and
  `vault-items` pin. The existing fixture tests prove it, run unchanged. Vaultwarden sync no longer
  exists, so there is nothing to keep writing for it.

Out of scope:

- The Kemlock API client, sign-in, tokens, the sync cursor and the device list
  (`docs/plans/add-kemlock-server-sync.md`).
- The `kem1` item and manifest crypto (`docs/plans/add-account-crypto.md`). This plan calls both.
- Moving WebDAV spaces and `bmc-space:` invites to server spaces (`docs/plans/add-server-spaces.md`).
- Syncing with Vaultwarden or Bitwarden apps in any way, which was removed. The move only reads an
  old home.
- Writing to, closing or deleting anything in the old store, and any way back to it.
- The `SyncSettings` invariant, owned by `docs/plans/add-kemlock-server-sync.md` (its task 2.1),
  which this plan uses.
- Gating: none. The move adds no gate of its own, and sync is free.

## Decisions for the owner

Decided by the owner on 2026-11-21: every recommendation below, as the tasks assume. Decisions 2
and 3 were then dropped with Vaultwarden and Bitwarden sync: the move never writes to Vaultwarden.

The tasks assume the recommended answer of each. Another answer changes only the task named.

1. **What happens to a WebDAV file after the move?**
   - (a) Stop writing it, as the server design says. Other phones on that file keep working but
     stop seeing this phone's changes until they move too.
   - (b) Keep syncing it beside the Kemlock API until the person turns it off. This costs little
     (Design 7's mechanism), but the vault then lives in two places.

   Recommended: (a). Task 5.3 assumes it.
2. **Offer "Go back to Vaultwarden"?** Dropped: nothing is trashed or closed, so there is nothing
   to restore. Task 4.4 was dropped with it.
3. **Close a sealed home?** Dropped: the move leaves every home as it is. Task 4.2 was dropped with
   it.

## Design

What shapes the approach:

- **One store syncs the vault's own entries.** `SyncSettings` holds `personal` (WebDAV) or the
  Kemlock Server target, never both (`lib/features/sync/sync.dart`); spaces sync through WebDAV
  beside either. A `vaultwarden` member left by an older build names the home a move reads; no
  scope syncs it.
- **The Vaultwarden read is hardened, and only reads.**
  - `VaultwardenMoveRead` (`vw_move_read.dart`) reads the vault, claims the home's items and merges
    with `mergeScope`. Nothing is written, trashed or deleted on the server.
  - Its removal guard counts losses over a day (`lostLately`, the November audit's finding 7), and
    the reader refuses values without a MAC (60104e2f, finding 1).
  - The home never held logins or accounts on a security key: they stay on the phone.
  - A plain home held back kinds the person hadn't agreed to have written in the clear
    (`plainKinds`), and entries too long for an item's notes.
  - Linked logins are the person's own: Kemlock owned only their code and its `Kemlock` field
    (`EntryClaim.own == false`).
- **Signing in to the old account** (`vw_sign_in.dart`) takes the master password and a second step
  typed in (an authenticator code or an email code), or the account's personal API key. A YubiKey
  OTP step is not offered, as the owner dropped Yubico OTP, and a step the app can't do, such as
  Duo, points to the API key.
- **Files are already on the phone as `KMA1`.**
  - The attachment store keeps each note's file as its `KMA1` bytes.
  - A sealed home held those bytes; a plain home held the plain file, under Bitwarden's attachment
    key, which the read decrypts; WebDAV keeps `backmycodes-file-<id>` as the `KMA1` bytes.
  - Each read already downloads what the phone lacks (`vw_downloads.dart` for a home,
    `attachment_sync.dart` step 5 for WebDAV).
- **Ids.** New entries get v4 UUIDs (`core/ids.dart`). Vaults from 0.1.0 carry ids such as `acc-1`
  (`test/fixtures/legacy-v0.1.0.json`), and others carry 16-hex ids. On the Kemlock API every item
  id is a UUID: `crypto.md` "Legacy ids" maps any other id under its owner, through
  `add-account-crypto`'s `legacy_ids.dart`. The entry's JSON keeps its own id, and the merge pairs
  copies by it.
- **Planned move of code.** The add-browser-extension change (tasks 2.3 and 2.4) moves
  `lib/models`, the sync merge and the Vaultwarden reader into `packages/kemlock_core`. The move's
  logic is written without Flutter, so it moves with them.

Goals: no entry or file is lost on any path (killed, refused, offline, two phones at once, an item
the phone can't read). The released formats stay untouched, with nothing written into a
Vaultwarden item or a WebDAV file. New sync code stays small: the old store is read by code that
already existed, and the move only orchestrates it. Not goals: a converter from `bw` items to `kem1` that bypasses the
phone's vault, and moving several vaults in one step; each vault moves at its own sign-in.

1. **The move reads the old store once, then uploads the vault.**
   - The move first reads the old store once, with files: `VaultwardenMoveRead` for a home, which
     only reads, or the WebDAV personal run. Then it uploads the vault's own entries from the
     phone.
   - The server design says "read the home through `/api/sync` and open each entry". The read does
     exactly that, with the MAC checks, duplicate rules, removal guard, `combineKeyCopies` and file
     downloads already tested.
   - Weighed: translating each `bw` item straight to `kem1`. Rejected: it skips the merge with this
     phone's unsynced edits, and needs a second decoder held to the same fixtures.
2. **Every own entry moves, of every kind the Kemlock API carries.**
   - The source set is the vault's own lists after the last sync, not the home's items. Logins,
     accounts on a security key, plain-held entries (`paused`) and too-long entries all move.
   - The kind list is the Kemlock Server sync plan's, so a kind added later moves with no code
     here.
   - Batches hold at most 500 items, in kind order: accounts, backup codes, keys, accounts on a
     key, notes, passkeys, contacts, cards, identities, logins. A login's `accountId` then never
     points at an item a stopped move hasn't sent.
   - Each item's id is the entry's id when it is a UUID, else its legacy-id UUID under the user's
     owner. The mapping is fixed, so a resent batch and a second phone moving the same vault send
     the same UUIDs.
   - Duplicate tags: if `docs/plans/add-duplicate-cleaner.md` has landed, its cache tags the moved
     items on the device as it tags any change (its task 3.2). With server matching on, the copy
     step's batches go through that plan's tag provider (its task 7.1), so `cred` tags travel with
     the move's writes. If the cleaner hasn't landed, nothing is tagged here, and its backfill tags
     the items later.
3. **A resend creates only what is absent, then compares, then merges.**
   - A first write asks the server to create the item only if no item has that id: a batch write
     with `expectedRevision: null` (or `If-None-Match: *` on `PUT`). An id that exists is a 409
     `stale-revision` naming `currentRevision`, and a batch is all or none, so the phone reads the
     vault through `GET /sync` and decides each item before it sends.
   - When the item exists, the phone reads it, decrypts it and compares the canonical JSON. If they
     are equal, the item is done. If they differ, another device moved first: the phone merges the
     single entry with `mergeScope` and writes the merge with `If-Match` on the read revision.
   - This covers both a resend after a crash and two phones moving at once.
   - Weighed: a `PUT` without a precondition. Rejected: it overwrites the first phone's newer
     field.
4. **The check reads everything back.**
   - After the last batch and the files, the phone signs one manifest for the user's owner, as
     `add-account-crypto` design 6 requires after a move. The check then reads `/kem/v1/sync` from
     an empty cursor and decrypts each item with the account crypto plan's item code.
   - It compares each entry's `sha256(canonical(toJson()))` with the hash recorded when the entry
     was sent. It also checks that the signed manifest it just sent lists every moved id at its
     revision, and that the server returns that manifest.
   - The server reports no size or SHA-256 for a file (task 1.1), so the phone downloads each moved
     file and compares its SHA-256 with the one it recorded, or opens it with its key when another
     phone uploaded it.
   - The sent hashes are kept in the progress record, so a check after a restart needs no
     recomputation. A local edit made after the copy is not a mismatch: it goes up at the first
     Kemlock API sync.
5. **Progress lives in one sealed record, `backmycodes_kemlock_move`.**
   - It is sealed with `saveEncryptedValue` like the sync settings, and deleted with its vault by
     suffix (`VaultRegistry.removeVaultData`):

     ```json
     {"v":1,"source":"vaultwarden","server":"https://vault.example.com","home":"<home id>","mode":"sealed",
      "step":"copy","sent":{"<id>":"<sha256 b64>"},"files":{"<attachment id>":"<sha256 b64>"},
      "checked":false,"startedAt":1795300000000}
     ```

   - The steps are `sync`, `copy`, `files`, `check`, `oldStore` and `done`. Each step is
     idempotent, so a resume restarts the recorded step.
   - After `done`, the record keeps `finishedAt` and the result, which the result screen reads.
   - While a move is unfinished, the scheduler runs no sync of the vault's own entries. Spaces keep
     syncing, and edits on the phone wait for the first Kemlock API sync.
6. **The old store is left as it is.**
   - After the check, the last step (`oldStore`) writes nothing to the old store. A Vaultwarden
     home is `homeLeft`: the `vaultwarden` target is dropped from the settings and its scope
     forgotten. A WebDAV file is `fileLeft` (Design 10).
   - Nothing is trashed, closed or deleted in the home, and no item is unlinked from the person's
     logins. The person deletes the home on the server if they want it gone.
   - An item the phone can't read stays in the home, left out of the merge; it doesn't stop the move.
7. **No copy stays in sync.** Dropped with Bitwarden sync: after a move, `SyncSettings.kemlock`
   alone holds the vault's own entries, which is the Kemlock Server sync plan's `SyncSettings`
   invariant (its design 2 and task 2.1). This plan relies on it and adds nothing to it. An older
   build keeps the Kemlock target among its unknown keys.
8. **No device list is read.** Dropped with Bitwarden sync: the device list and its 30-day rule
   only decided whether a plain home's copy was still needed.
9. **No "Go back to Vaultwarden"** (owner decision 2, dropped). The move never writes to
   Vaultwarden, so there is nothing to restore.
10. **A WebDAV file is synced once, then left alone** (owner decision 1).
    - After the check, `SyncSettings.personal` is set to null and the folder is left as it is.
    - Phones that move later merge in by id, and nothing is lost.
    - Weighed: keeping the WebDAV scope running beside the Kemlock API (cheap, but the vault then
      lives in two places).
11. **A vault kept in a Vaultwarden home points to the move.**
    - Kemlock no longer syncs with Vaultwarden, so a vault whose settings still hold a
      `vaultwarden` home shows a line in Settings › Sync: signing in to a Kemlock Server moves the
      vault from Vaultwarden, nothing is written to Vaultwarden, and WebDAV sync stays off until
      then.
    - The line needs no `/api/config` check: it shows for the stored home.

Risks and how the plan meets them:

- **A server passes the check, then drops items.** The old store is untouched, so the move can read
  it again. The signed manifest shows later loss or rollback as tampering.
- **The old account can't be signed in to.** A refused password, a wrong code, or a second step the
  app can't do (a YubiKey OTP, Duo) stops the move before anything is copied. The sheet says why, and
  the API key is the other way in.
- **WebDAV phones drift from moved ones.** The move screen says so. A phone that moves more than
  180 days later can bring back entries deleted on the server, the same limit WebDAV tombstones
  have today.
- **A large vault takes long.** The move resumes per batch and per file. Files stream from the
  attachment store, and only counts are held in memory.
- **Ids from 0.1.0 aren't UUIDs.** They travel as their legacy-id UUIDs, and the entries keep
  their ids, so nothing on the phone or in the old stores changes. Task 8.2 moves
  `legacy-v0.1.0.json`'s vault. Because the owner is part of the mapping, such an entry moved
  later from the vault into a space gets a new UUID: the server sees a delete and a create, and
  the phone pairs the two by the original id.
- **The removal guard at the first Kemlock sync.** The Kemlock scope's `known` ids start as the
  checked set, so nothing counts as removed.

Rollout and rollback:

- Nothing changes until a person signs in to the Kemlock API, and declining keeps everything as it
  was. The old store is never written, so there is nothing to roll back there.
- An older build ignores `backmycodes_kemlock_move` and the Kemlock target as unknown keys, and sees
  sync off after a move. Its entries stay on the phone.

Still open, and safe to settle later:

- The move screens' wording. No mockup of them is on the canvas yet.
- Whether the server's file route will report a SHA-256 later. It doesn't today (task 1.1), so Design
  4's download fallback is the only path; a hash would only replace the download.

## Behaviour

### Starting the move

- **The move is offered at the first Kemlock API sign-in.** This applies to a vault whose own
  entries were kept in a Vaultwarden home or sync with WebDAV, at its first successful sign-in to
  the Kemlock API. The move screen shows before the Kemlock API's first sync, and nothing is
  written to Kemlock Server before the person confirms. Nothing is ever written to the old store.
  Declining leaves the Kemlock API off for the vault's own entries.
  - A sealed home on vault.example.com, at the first Kemlock API sign-in: the move screen opens,
    and the server holds no `kem1` item of the vault yet.
  - The person taps Not now: nothing is written through the Kemlock API, and the old home isn't
    touched.
  - A vault that synced nowhere signs in: there is no move screen, and the first sync uploads the
    vault as for any new vault.
- **A Vaultwarden home is signed in to before it is read.** The sheet asks for the old account's
  master password. If the account has a second step, it asks for an authenticator code or an email
  code. The account's personal API key is the other way in. A YubiKey OTP step is not offered (the
  owner dropped Yubico OTP), and neither is Duo, so the sheet points to the API key.
  - An account with an authenticator app: the password, then the code, and the read goes on.
  - An account whose second step is a YubiKey OTP: the sheet says Kemlock can't do that step and
    offers the API key.
  - A wrong password: "Vaultwarden didn't accept that email and password", and nothing is copied.
- **The move screen says what moves and what stays.** It shows:
  - the entries that move, by kind, and how many files;
  - what happens to the old store: a Vaultwarden home or a WebDAV file stays exactly as it is, and
    this phone stops using it.

  Scenarios:
  - A sealed home of 40 codes and 3 notes with 2 files: the screen lists 40 codes, 3 notes and 2
    files. It says the home is only read and stays as it is.
  - A plain home: the screen says its items stay in Vaultwarden untouched, and that this phone
    stops using them.

### The copy and the check

- **The old store is read once before the copy.** That read, files included, is merged into the
  vault first. If it stops (removal guard, home gone, network, wrong key), the move stops
  with that problem before copying anything.
  - Another phone added "Orbit" after this phone's last sync: "Orbit" moves too.
  - The read would remove more than a quarter of the entries: the move stops and asks the guard's
    question, as a sync does.
- **Each entry becomes a `kem1` item.** A UUID id stays the item id; any other id is mapped to its
  legacy-id UUID, and the entry keeps its own id inside. Every kind the Kemlock API carries moves,
  including entries Vaultwarden never held: logins, accounts on a security key, cards, identities,
  and entries a plain home held back. Batches hold at most 500 items, in kind order. One manifest
  is signed after the last batch.
  - A 0.1.0 account with the id `acc-1`: the server holds a `kem1` item under the UUID the
    server's legacy-id vector gives, whose entry still has the id `acc-1`.
  - 12 logins that the home never held become 12 `kem1` items.
  - 2 keys a plain home held back become `kem1` items, encrypted like any other.
- **Every note's file moves as its `KMA1` bytes.** A file the phone lacks is first fetched by the
  read. The move doesn't reach the check while a named file is neither on the phone nor on the
  Kemlock API.
  - A file a plain home keeps as the plain file: the Kemlock API holds the phone's `KMA1` bytes.
  - A file nobody can supply: the move stops with "A file is missing", names the note, and changes
    nothing in the old store.
- **The check reads the vault back from Kemlock Server.** The vault is read back from the start.
  Each item's id and entry hash, and each file's size and hash, must match what was sent. A
  difference or a missing item stops the move, and the next attempt resends what differs. The old
  store is never written, before the check or after it.
  - One of 43 items is missing on read-back: the move stops, and the next attempt resends it.
  - Everything matches: the move goes on to its last step, which leaves the old store as it is.

### The old store

- **A Vaultwarden home stays as it is.** After the check, the move only stops using the home. It
  writes nothing: no item or note is trashed or deleted, and no code is unlinked from the person's
  own logins. The result says the home was left as it is (`homeLeft`). The person deletes the home
  on the server by hand if they want it gone.
  - After the move, every item and the home note in the Vaultwarden account are as they were.
  - A sealed item of a kind this build can't read: it stays in the home, left out of the copy, and
    the move finishes.
- **A WebDAV file stays as it is.** After the check, this phone stops syncing the vault's own
  entries with WebDAV (`fileLeft`). It never changes, writes or deletes `backmycodes-sync.json` or
  any `backmycodes-file-*` file, and its spaces keep syncing.
  - After the move, every file in the folder keeps its bytes and dates, and spaces still sync.
  - Another phone on the same file keeps reading and writing it as before. This phone no longer
    sees its changes until it moves too.
- **A vault kept in a Vaultwarden home is pointed to the move.** Kemlock no longer syncs with
  Vaultwarden, so Settings › Sync says that signing in to a Kemlock Server moves the vault from
  Vaultwarden, that nothing is written to Vaultwarden, and that WebDAV sync stays off until then.
  - A second phone with the same home moves too: its entries merge in by id, and nothing is
    duplicated.

### Resuming and screens

- **The move resumes where it stopped.** Its progress is kept sealed with the vault: the source,
  the step reached, the items and files confirmed, and the check. The move resumes at the next
  opening of the vault or at Try again. A batch sent again makes no second item. An item already on
  the server with other values is merged field by field, never overwritten.
  - Closed after 300 of 900 items and opened again: the other 600 go up, and none is sent twice.
  - Two phones move one home at once. The second finds an item with an older value of one field: it
    merges, writes with `If-Match`, and no edit is lost.
- **The move shows its progress and result.** The step being run is shown with counts: sync, copy,
  files, check, old store. The result shows what moved by kind, what happened to the old store, and
  what was left with its reason. Leaving the screen doesn't stop the move.
  - The result lists the items by kind and the files, and says the Vaultwarden home or the WebDAV
    file was left as it is.

### Staying on WebDAV sync

- **Staying writes what it always wrote.** WebDAV sync stays for vaults that don't move, byte for
  byte as the released fixtures pin them. The move adds no field, key or file to it, and writes
  nothing to Vaultwarden.
  - The WebDAV fixture tests over `test/fixtures/sync` and `test/fixtures/vault-items` pass
    unchanged.

## Tasks

### 1. Contract with the server

Coding agents don't run builds, tests, CI or `pub get`. Each "Verify" names the test that the single
build-and-test pass after merging runs, or a check the main session or the owner makes after merging.
The commit scope is `sync`, added to `CLAUDE.md` by the main session before building starts.

- [x] 1.1 Once `../kemlock-server`'s OpenAPI spec exists, find or request what the move needs (item
  ids are UUIDs, with older ids mapped on the phone by `crypto.md` "Legacy ids", so no string ids):
  - a create-if-absent op in `items:batch`, or `If-None-Match: *` on `PUT`;
  - a stored file's size and SHA-256.

  Verify by naming each operation and field in Design 3 and 4.

  Read from the server's `build/vertical-slice` (`routes/items.rs`, `routes/files.rs`,
  `routes/contract.rs`, `dto.rs`), 22 November 2026:
  - **Create-if-absent: served, both ways.** `PUT /kem/v1/items/{id}` takes `If-None-Match: *`
    (201), and a batch write whose `expectedRevision` is null is a new item (`If-Match: <n>`
    and `expectedRevision: <n>` replace). An id that exists is a 409 `stale-revision` naming
    `itemId` and `currentRevision`, the whole batch refused (all or none); an id that is
    another owner's is a 409 `already-exists`. A tombstone counts as existing, so a create over
    one is also a 409. The server has no `GET /items/{id}`, so the phone reads an item through
    `GET /sync`. `KmApi.batch` and `FakeKemlockServer` already do all of this; nothing is built.
  - **A file's size and SHA-256: not served.** `FileDto` is `{fileId, itemId, size, status}`,
    and there is no listing route; a file is reached by `GET /items/{id}/files/{fileId}` and
    nothing else. The size is the one announced at upload. Design 4's download fallback is
    therefore the only path: the phone downloads each moved file and compares its SHA-256 with
    the one it recorded, or, for a file another phone uploaded, opens it with its key. The fake
    server matches the real one and reports no hash, so nothing is built there either.
- [x] 1.2 Agree with `docs/plans/add-kemlock-server-sync.md` on the Kemlock target's place in
  `SyncSettings`. Verify by updating Design 7 to that name. (The name is `SyncSettings.kemlock`.
  The `/api/config` flag and the device registration's identifier were dropped with Bitwarden
  sync.)

### 2. The move's plan and progress

- [x] 2.1 Add the progress record `backmycodes_kemlock_move` (Design 5). It keeps unknown keys, is
  sealed with `saveEncryptedValue`, and is deleted with its vault by suffix. Verify with a unit
  test that it round-trips, keeps unknown keys, and is removed by `VaultRegistry.removeVaultData`,
  and that `test/vault/unknown_sealed_value_test.dart` lists the key.
- [x] 2.2 Add the plan: every own entry of the kinds the Kemlock API carries, in batches of at most
  500 in kind order (cards and identities included), each with its item UUID (the entry's id or its
  legacy-id UUID) and `sha256(canonical(toJson()))`. Verify with unit tests:
  - 1,201 entries give 3 batches;
  - a login comes after its linked account;
  - logins, accounts on a key, cards, identities, and held-back and too-long entries are in the
    plan;
  - `acc-1` gets the server's legacy-id vector UUID, and a UUID id is left as it is.

### 3. Copy, files and check

- [x] 3.1 The sync step signs in to the old Vaultwarden (the master password, an authenticator or
  email code, or the personal API key; no YubiKey OTP), reads the home once with files, or runs the
  WebDAV personal run, and stops the move with that read's `SyncProblem`. Verify with
  `fake_vaultwarden.dart` and `fake_webdav.dart` that another device's new entry is in the plan, that
  the Vaultwarden fake sees only reads, and that the guard's stop leaves the Kemlock API untouched.
- [x] 3.2 The copy step creates only absent items, compares and merges (Design 3), and records each
  sent hash once the server confirms it. Verify with the Kemlock Server sync plan's fake API:
  - a batch sent twice leaves one item per id;
  - an equal existing item is skipped;
  - an older field is merged and written with `If-Match`.
- [x] 3.3 The files step uploads each moved note's `KMA1` bytes from the attachment store, or stops
  with "A file is missing". Verify that a plain home's file arrives as the phone's `KMA1` bytes,
  byte for byte, and that a missing file stops the move before the check.
- [x] 3.4 The check step (Design 4) signs one manifest after the last batch and the files, then
  reads `/kem/v1/sync` from an empty cursor and compares ids, hashes, the manifest and the files,
  with the download fallback. Verify:
  - exactly one manifest is sent, after the last batch;
  - one missing item stops the move and is resent next time;
  - one changed byte fails the check;
  - a local edit after the copy is no mismatch.
- [x] 3.5 Resuming: start from the recorded step at vault open and at Try again, and pause the
  vault's own sync while a move is unfinished. Verify with a test that kills the runner after each
  step and resumes it to the same server state, and a scheduler test that spaces still sync.

### 4. The old store

- [x] 4.1 Finish with the old store without writing to it (Design 6): a Vaultwarden home is
  `homeLeft`, a WebDAV file is `fileLeft`. Verify that the Vaultwarden fake sees only reads and that
  the WebDAV fake sees no write.
- [x] 4.2 Dropped with Bitwarden sync.
- [x] 4.3 Dropped with Bitwarden sync.
- [x] 4.4 Dropped with Bitwarden sync.

### 5. Settings and the other phones

- [x] 5.1 End the old store's settings after the move: drop the `vaultwarden` target and forget its
  scope (`homeLeft`), or set `personal` to null and forget its scope (`fileLeft`), through the
  `SyncSettings` invariant that `docs/plans/add-kemlock-server-sync.md` task 2.1 adds. This plan
  doesn't change the invariant. Verify with `sync_store_test.dart` that a move leaves
  `vaultwarden` and `personal` null beside the Kemlock target. (Checked in the new `km_move_end_test.dart`, which tests the function that
  makes the settings, rather than in `sync_store_test.dart`.)
- [x] 5.2 The line in Settings › Sync that points a vault kept in a Vaultwarden home to the move
  (Design 11). Verify with a widget test of the sync sheet and `test/i18n/messages_test.dart`.
- [x] 5.3 After the check, WebDAV's `personal` is set to null and nothing is written to the folder
  (owner decision 1). Verify with `fake_webdav.dart` that the folder's files keep their bytes and
  dates, and that spaces still sync. (The settings and scope states are checked in `km_move_end_test.dart`, and
  spaces syncing without the vault's own entries in `km_move_scheduler_test.dart`. A byte-and-date comparison of the
  WebDAV folder against `fake_webdav.dart` was not written; the WebDAV old store writes nothing by construction.)

### 6. The Bitwarden copy

- [x] 6.1 Dropped with Bitwarden sync.
- [x] 6.2 Dropped with Bitwarden sync.
- [x] 6.3 Dropped with Bitwarden sync.

### 7. Screens

- [x] 7.1 The move sheet: what moves by kind, the file count, the old store's fate, and Move and Not now. Verify with widget tests for a sealed home, a plain home
  and WebDAV, and that Not now writes nothing.
- [x] 7.2 Progress by step with counts, and a result that lists what moved and what was left with
  why, with the move continuing when the sheet closes. Verify with widget tests over a fake runner.
- [x] 7.3 Translate every new string into each language the app ships. Verify with the i18n
  completeness test.

### 8. Integration

- [x] 8.1 Keep the fixture tests unchanged (nothing under `test/fixtures` or those tests was touched; the pass after merging confirms): `formats_test.dart`, `items_formats_test.dart`,
  `sync_fixtures_test.dart`, `sync_every_kind_test.dart` and `sync_contacts_fixture_test.dart`.
  Verify in the single build-and-test pass after merging that they pass, with `git status` clean
  under `test/fixtures`.
  (Checked by history against 821d0660, the commit that wrote this plan: none of the five tests has a commit since, and no
  file under `test/fixtures` was modified or deleted since it, apart from files of `fixtures/server` that were themselves
  added after it. The fixtures the five read, `legacy-v0.1.0.json`, `sync/sync.json`, `vault-items/sync-every-kind.json`,
  `vault-items/sync-with-contacts.json`, `vaultwarden/formats.json`, `vaultwarden/vault-items.json` and `keys/kemlock/`, are
  untouched. Two files were added under the paths they use, `vaultwarden/code-websites.json` and `keys/acvp/ml-kem-1024.json`,
  and none of the five names either or lists a directory. `git status` is clean under `test/fixtures`. Their passing is for
  the pass after merging.)
- [x] 8.2 Move the vault of `legacy-v0.1.0.json` through the fake Kemlock API. Verify that every
  entry id, such as `acc-1`, comes back through the check inside its entry, under its legacy-id UUID.
- [ ] 8.3 Against a running Vaultwarden and a running Kemlock Server:
  - move a sealed home with files, and check the Vaultwarden account is unchanged afterwards;
  - move a plain home, and check the same.

  Add the test beside `mobile/test/kemlock_server/`, run only with `VAULTWARDEN_URL` and
  `KEMLOCK_URL` set. The main session runs it once after merging, and records the result here.

  Not written: it needs a running Vaultwarden and Kemlock Server, which this pass had no access to.
  The move's wiring is covered by the fake-server tests of the steps and the runner (tasks 3.1 to
  3.5, 4.1 and 8.2).

## Dependencies

- `docs/plans/add-account-crypto.md`: the `kem1` item encryption, legacy ids, and the signed
  manifest and its rule, which the copy and the check use. It lands first.
- `docs/plans/add-kemlock-server-sync.md`: the Kemlock API client, sign-in, the Kemlock target
  and invariant in `SyncSettings`, the kind list and the fake API the tests use. It lands first.
- `docs/plans/add-server-spaces.md`: moves WebDAV spaces and invites. It comes after this plan and
  leaves spaces syncing through WebDAV until then.
- `docs/plans/add-duplicate-cleaner.md`: if it has landed, its tasks 3.2 and 7.1 tag the moved items
  (Design 2); if not, its backfill tags them later.
- `docs/plans/add-cards-identities-and-websites.md`: new kinds that move with no code here, since
  the move takes the Kemlock API's kind list.
- `docs/plans/add-credential-exchange.md`: no direct tie. Imports land in the vault, and so move
  like any entry.
- The add-browser-extension change, in git history before 5ba88b42: its planned move of the sync
  code into `packages/kemlock_core`. The move's code stays free of Flutter, so it can follow.
