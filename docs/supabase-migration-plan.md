# Keel on Supabase: migration plan (scope)

> Started 21 Nov 2026. **Status (20 Dec 2026): scope agreed (§1 to §9). Added 13 Dec: where
> the abstraction goes (§10), local-only mode and the upgrade (§11), how every feature gets
> tested on both platforms (§12), and the build plan (§13). Added 20 Dec: a test gate for
> every milestone, the tooling the gates need, and a new P1 order (§13.1). P1a is done on both
> platforms (iOS in 1.0.1 build 61 on TestFlight; Android in the versionCode 6 bundle); P1h is
> done (21 Dec 2026, §8); P1f, P1b, P1c, P1d, P1e and P1g are done (22 Dec 2026, §8); 1.1.0 is set on both (23 Dec 2026: iOS build 62, Android versionCode 7); the P1 exit (1.1.0 on real phones) is next. P2 is done (31 Dec 2026); P3a, the iOS sync engine, is built and through three independent reviews, and P3b, its Android port, is built and reviewed (31 Dec 2026, §13.2); P3c has started: both Supabase providers pass the scenarios against the dev project. Every decision in §9 is answered (D10 to D14 on 20 Dec 2026). P2 was reviewed with the owner on 28 Dec 2026 (§13.2): health stays in P2, email accounts confirm first (D3); there's no local stack (P2 to P4 test on the hosted dev project), and tombstones are never purged, only emptied.**
> This file is the source of truth for the backend work.
>
> §1 to §9: every claim about the current code was read from the repo on 21 Nov 2026 (branch
> `healthkit-isolation`, iOS build 59, Android versionCode 3). §10 to §13 and R8 to R13 were
> read on 13 Dec 2026 (`main`, iOS build 61, Android versionCode 5). Supabase details in §10
> (SDK versions, Data API exposure, sign-in flows, CLI) were checked against Supabase's
> changelog and docs on 13 Dec 2026; region, plan and email details in §6 and §7 still need
> checking before P2.

## Context

Today Keel is **local-only on both platforms**. Nothing leaves the phone:

- **iOS:** SwiftData, CloudKit mirroring off (`cloudKitDatabase: .none`) since commit 4a2af68
  because App Store 5.1.3(ii) bans health information in iCloud. No sign-in in V1: identity is
  a Keychain `local-<UUID>` (`Keel/Services/AuthService.swift`). The only entitlement is
  HealthKit. A sync seam exists but is a no-op: `SyncProvider` / `SyncEngine` /
  `RemoteMapping` (`Keel/Persistence/Sync/`), with `AppEnvironment.makeProvider()` returning
  `NoopSyncProvider`.
- **Android:** Room (`keel-main.db` + a separate `keel-health.db`), identity is a DataStore
  `local-<UUID>` (`core/data/.../LocalIdentity.kt`). Tables carry the sync envelope columns
  (`ownerID`, `createdAt`, `updatedAt`, `deletedAt`, `syncStatusRaw`) but there is **no sync
  engine**, and decision D21 of the port plan deliberately skipped `OwnershipMigration`. The
  release build has **no `INTERNET` permission**.
- **Shared today:** the versioned `.keelbackup` JSON format with fixtures in `fixtures/backup/`
  that both platforms read and write. This is the only cross-platform data path.

**Goal:** one Supabase backend that both apps sync to, so her data is backed up off the phone,
follows her to a new phone, and works across iPhone and Android with one account. Existing
customers move across **without losing or re-entering anything**.

---

## 1. Goals and non-goals

**In scope**
1. One Supabase project for real use (prod, created at P5) plus the dev project (D13), shared by
   the iOS and Android apps.
2. Accounts: sign-in that works on both platforms, so one account spans iPhone and Android.
3. Two-way, offline-first sync of her own records (§3). The local database stays the source
   of truth on each device; the server is the meeting point between devices.
4. Migration of existing customers' on-device data into their new account (§5).
5. Account deletion that removes server data too (App Store 5.1.1(v), Google Play account
   deletion rules).
6. The compliance work that has to ship with it (§6): privacy policy, consent, App Store
   privacy label, Play Data safety, data residency.
7. The client fixes that must land **before** any data is uploaded (§4).

**Out of scope for this migration (can be later projects)**
- Anything server-side that reads her data: analytics on health records, AI, push content,
  clinician sharing, web app. The server stores and syncs; it does not interpret. (D2: Apple
  Health / Health Connect data **is** stored so it can feed insights shown back to her later,
  but building those insights is its own future project, §6.)
- Realtime (live push of changes between devices). Sync on foreground and after edits is
  enough for a journal app.
- Payments / subscriptions (no StoreKit or Play Billing today).
- Syncing device preferences (theme, colour mode, mood icons, reminder times, app lock).
- Remote push notifications. Reminders stay local, scheduled from synced medicines.

---

## 2. Principles

- **Opt-in, never silent.** Her data was promised to stay on her phone. Nothing is uploaded
  until she chooses to back up and sync, signs in, and agrees to the new terms. Local-only
  stays a first-class mode for anyone who never opts in (D1, owner).
- **Local-first.** Every screen keeps reading the local store. Sync failure, no network, or a
  server kill switch never blocks logging and never deletes local data.
- **No data loss is the release bar.** Migration is idempotent, resumable, and verified by
  count before it reports success. The local copy is never deleted as part of migration.
- **One contract, two clients.** Table definitions live once in `supabase/migrations/`.
  Shared JSON fixtures (as `fixtures/backup/` does today) prove both clients encode and
  decode rows the same way.
- **The backend stays swappable.** No Supabase types above the repository layer (CLAUDE.md
  architecture rule). iOS gets a `SupabaseSyncProvider` behind the existing `SyncProvider`
  protocol; Android gets the same seam ported.

---

## 3. What syncs

| Record (iOS model / Android table → server table) | Syncs | Notes |
|---|---|---|
| `UserProfile` / `user_profile` → `profiles` | Yes, split | One row per account, on the id every phone gives it (P1d, R12): name, birth year, mobile, contact email, pathway, region, hysterectomy, periods-not-applicable. **Device fields moved out** (P1d): onboarding and the health connection are per phone (`DeviceState` / `device_state`, never synced), and the phone's details (language, time zone, app and OS version, model) aren't stored. |
| `CheckIn` / `check_in` → `check_ins` | Yes | Many per day is normal; no natural key. |
| `Symptom`, custom only / `symptom` → `symptoms` | Yes | Her own symptoms. |
| `Symptom`, built-in | No rows | Built-ins come from `SymptomCatalog` on each device. Needs stable IDs first (§4, R2). Her choices (a chip she moved or removed) sync as her own small records, one per built-in she changed (`SymptomChoice`, P1b; owner, D6). |
| `CheckInSymptom` / `check_in_symptom` → `check_in_symptoms` | Yes | After the built-in ID fix. |
| `CycleEntry` / `cycle_entry` → `cycle_entries` | Yes | Her logged periods only (imported flow lives in the health store). Natural key (type, day), id from the key (P1c). Carries its `day`, the date she logged it for (P1e, R6). |
| `Medication` / `medication` → `medications` | Yes | Each device schedules its own reminders from these rows after a pull. |
| `MedicationLog` / `medication_log` → `medication_logs` | Yes | Natural key (medicine, day, slot), id from the key (§4, R4; P1c). Carries its `day` (P1e, R6). |
| `ActivityLog`, manual / `activity_log` → `activity_logs` | Yes | Includes eating yes/no and manual sleep. Natural key (activity, day), id from the key (P1c). Carries its `day` (P1e, R6). |
| `Insight` | No | Derived by `PatternEngine` on each device. |
| `ChatMessage`, `DailySummary` | No | Purged in V1; drop from the schema later. |
| `HealthSample`, `HealthActivitySample`, `HealthFlowSample` (iOS health store, Android `keel-health.db`) → `health_samples`, `health_activity_samples`, `health_flow_samples` | **Yes (owner, D2)**, behind its own consent | For insights shown back to her only, never studied across users (owner, D2). Upload only, through its own sync path and tables, so the "health data never mixes with her entries" isolation stays. Rows record source platform and device; two phones importing the same day need a natural key (type + day + source) like R4. Her consent for this is separate from her entries (§6). The server copy is a backup and analysis store; each phone still reads its own import. |
| Settings (`SettingsStore` / DataStore): theme, mood pack, colour mode, reminder config, health item switches | No | Device preferences. Candidate for later. |
| App lock PIN, local owner id, notification state | Never | Device secrets and device state. |

---

## 4. Client fixes before any upload (the "migration-ready" release)

These were found reading the code. Each one would corrupt or lose data if sync were switched
on as is. They ship first, in a release with **no networking**, so every existing install is
in a clean state before it can upload.

| # | Finding | Where | Fix |
|---|---|---|---|
| R1 | If the iOS store fails to open, the app **deletes both stores and starts empty**. Tested 2 Dec 2026 with a macOS probe that copies `KeelSchema`'s setup. The open fails, so the stores get deleted, on: a property type change; adding `.unique` where duplicates exist; downgrading across either of those; an unreadable or corrupt file; **any schema change (even adding one optional field) while the phone's storage is full**; and a problem with the health store alone (which still deletes the main store). In each of these the data was still intact on disk; the deletion is the only loss. Additive changes, new models and additive downgrades open fine. Renaming without `originalName` doesn't fail but silently empties that field. | `Keel/Persistence/KeelSchema.swift:75` (`destroyStore`) | Real `VersionedSchema` + `MigrationStage`s for every shipped schema; on failure, keep the file aside and show an honest error, never delete. Test by opening stores written by builds 53 to 59. Android: Room migrations from schema version 1, tested with Room's migration test helper. |
| R2 | Built-in symptoms get a **random UUID on each device** (`ownerID ""`, marked synced so never uploaded). Her check-in symptom links point at that per-device UUID, so on a second device the links point at nothing. | `SymptomRepository.swift:39` to `:71` (iOS); same on Android | Stable IDs for built-ins (a UUID derived from the catalog name, identical on both platforms), plus a one-time local remap of existing links. Shared fixture proves iOS and Android derive the same IDs. |
| R3 | The pull cursor is the **highest client `updatedAt`** seen. A device whose clock is behind writes rows the other device never pulls. | `CloudKitSyncProvider.swift:76`, `TimestampCursor` | Server assigns a change cursor on every write; clients pull by that, with a small overlap, and apply idempotently. Client `updatedAt` is only for last-write-wins. |
| R4 | Per-day records have a natural key but random IDs. Two devices (or auto-log running on both) create **duplicate** medicine doses or activity rows for the same day. | `MedicationLog`, `ActivityLog`, auto-log in `MedicationRepository` | Deterministic IDs from the natural key (owner + medicine + day + slot; owner + activity + day) or a server unique constraint with merge. Decide which in the detailed plan; both platforms identical. |
| R5 | `UserProfile` mixes account fields with device state. Syncing it as is would make a new phone skip onboarding (and its Health and reminder steps). | `Keel/Models/UserProfile.swift:33` to `:47` | Split device state into a local-only record on both platforms. |
| R6 | Day-keyed records rely on each device's calendar. Across devices in different time zones, "which day" can disagree. | All day-keyed models | Prove with shared fixtures that both platforms store and read days the same way; add an explicit local-day column server-side if they don't. Done in P1e: they didn't (each phone read the day from a stored moment in its own zone), so each day-keyed record carries its `day` and keeps it everywhere (§8). |
| R7 | Android has no sync engine and no ownership re-stamp (D21). | `android/core/data` | Port `SyncEngine`, `RemoteMapping`, `OwnershipMigration` and their tests. |

Found on 13 Dec 2026, reading both apps for §10:

| # | Finding | Where | Fix |
|---|---|---|---|
| R8 | An edit saved while a push is in flight is marked synced without being uploaded. The engine collects pending rows, waits for the push, then marks every one of them synced, including any she changed during the wait. | `SyncEngine.swift:38` to `:44` | Mark a row synced only if its `updatedAt` still matches what was pushed. Scenario S4 (§12). |
| R9 | Re-stamping ownership sets every row's `updatedAt` to now. On a second phone, or after the same backup was restored on two phones, her older copies would then win every last-write-wins conflict. | `OwnershipMigration.swift:44` (`row.touch()`) | Mark the row pending without changing `updatedAt`. Same in the Android port. |
| R10 | Some iOS writes skip the sync bookkeeping. Changing an amount on Activities doesn't call `touch()`, so the edit never uploads. Activities and the check-in sleep row insert `ActivityLog` directly, bypassing the natural-key handling R4 needs. Clearing an eating answer hard-deletes the row, so other devices never hear about it. Android's repositories mark every write pending and soft-delete (checked 13 Dec 2026). | `ActivitiesView.swift:642` to `:647`, `CheckInModal.swift:535`, `EatingLog.swift:33` | Route these writes through a repository, and tombstone instead of deleting. Add a guard test on both platforms that fails if a synced model is inserted or deleted outside the persistence layer (like the theme-colour guard), plus a behaviour test per write. Done in P1g (§8); Android's eating answer was hard-deleted too. |
| R11 | Restore and "Delete all my data" hard-delete every row. That's right locally, but with sync on, a restore wouldn't tell the server which rows went, and an erase would leave the server copy. | `BackupService.swift:140` and `:221`, `AppEnvironment.eraseAllData`; Android `BackupDao`, `RecordEraser` | While syncing, restore merges (D11) and Delete all my data isn't offered (D12; Delete account goes through the server function). Local-only behaviour stays as it is. |
| R12 | Each device creates its own `UserProfile` with a random id, but the server keeps one profile per account, so a second phone would upload a second profile. | `UserProfile.swift:10`; Android `UserProfileEntity` | Every phone gives her profile the same name-based id (`user-profile`), so the server keeps one row per account under `(owner_id, id)` like every table, with `unique (owner_id)`. Done in P1d with R5 (this replaced `profiles.id = owner_id`, which needed special mapping in both sync engines). |
| R13 | The push sends every pending row in one request, with no order, batching or checkpoint. The cursor is kept in UserDefaults, apart from the data it describes. `Insight` is still pushed although §3 says it doesn't sync (`SyncEngine.swift:61`). `CloudKitSyncProvider` and `CloudKitDebugProbe` are dead code for a backend that 5.1.3(ii) rules out. | `Keel/Persistence/Sync/` | Engine rework in P3a (§13). |

Found on 21 Dec 2026, making the P1h upgrade fixtures:

| # | Finding | Where | Fix |
|---|---|---|---|
| R14 | Every iPhone marks her records "synced" although nothing has ever been sent. The engine runs at launch and after edits with the no-op provider, whose push succeeds without sending anything, so every pending row is marked synced. Seen on build 53: every record restored from the golden came back synced after one launch, and today's code does the same. Android has no engine, so its records all stay pending. | `SyncEngine.swift:38` to `:50`, `NoopSyncProvider.swift:8` | The upgrade (§5 step 3) queues every row whatever its status says. In local-only mode the engine doesn't run at all (S17). S1 starts from a store whose rows all say synced. |

---

## 5. Migrating existing customers

**Who is affected**

| Group | Today | What happens |
|---|---|---|
| A. iOS users (App Store 1.0, about 30 people per the owner, plus TestFlight) | Data on the phone, `local-<UUID>` owner | Covered by the flow below. At this size the rollout can be watched person by person. |
| B. Early TestFlight users | Owner id is an Apple user id from the old developer team | Treated exactly like A. We don't try to match old Apple ids (team changed in cd8f560). |
| C. Android internal testers | Data on the phone, `local-<UUID>` owner | Same flow as A. |
| D. Anyone who doesn't update | Old app, local-only | Unaffected. Old builds never talk to the server. |
| E. Updated but never opts in | New app, local-only | Unaffected (if D1 = local-only stays). |
| F. Lost or wiped phone before opting in | Nothing on the server | Nothing to recover. Say so honestly; `.keelbackup` files still restore. |

**The flow** (after the migration-ready release, 1.1.0 or later, has run on the device)

1. She chooses "Back up and sync" (More, plus a gentle invitation card she can tap or dismiss;
   wording per DESIGN_PRINCIPLES.md). **No interruption (D1):** never a modal, never on launch,
   never mid check-in; nothing she is doing waits on it. One screen says plainly what will be
   stored, where, and that she can delete it any time. This screen is the consent moment for
   sensitive information, with the Apple Health / Health Connect upload as its own choice (§6).
2. She creates an account or signs in: Sign in with Apple, Google, or email and password (D3).
   With email, Supabase sends a confirmation link first (owner, 28 Dec 2026, D3). She keeps
   using the app as normal while it waits, and the upload starts once she taps the link, which
   opens the app. Every email account is then confirmed, so she can always recover her password.
   The server says whether this account already has data.
3. Locally, every owned row is re-stamped from `local-…` to her account id
   (`OwnershipMigration.reassign`, already built and tested on iOS) and queued for upload.
4. Upload in dependency order (profile, symptoms, medicines, check-ins, check-in symptoms,
   cycle, medicine logs, activity logs), in batches, as upserts keyed by the row's own UUID.
   A checkpoint after each batch means a killed app or lost signal resumes, never duplicates.
5. If the account already had data (second phone, reinstall, iPhone to Android): merge, not
   replace. Same UUID: newer `updatedAt` wins, tombstones included. Different UUIDs: both kept.
   A per-day record's id comes from its key (P1c), so the same dose from two phones is the same
   UUID and merges by that rule (R4).
6. **Verify:** the server returns row counts per table for her account; the app compares them
   with what it meant to send. Only on a match does it say she's backed up. On a mismatch it
   retries and logs; it never claims success.
7. From then on, normal two-way sync on foreground and after edits.

Steps 3 to 7 run in the background. She keeps using the app the whole time, a quiet status
line in Settings shows progress, and if the app is closed the upload picks up next launch.

**Other paths**
- **`.keelbackup` into an account:** restoring a backup file while signed in uploads it the same
  way. This is also the fallback for anyone stuck in step 4.
- **Kill switch:** a server flag clients read on launch. Off means stay local-only, keep
  queueing, upload later. Nothing local is touched. The same config holds the lowest app version
  allowed to sync (1.1.0 to start, §13.2).
- **Sign out (D5):** removes her data from the phone (it's safe on the server), after a clear
  warning. Anything not yet uploaded blocks sign-out until it is, or she confirms losing it.

---

## 6. Compliance and legal (owner and legal sign-off needed)

This changes what Keel tells people about their data, so the legal side is part of the scope,
not a follow-up.

- **Data residency:** host the project in Supabase's Sydney region. Health information is
  sensitive information under the Australian Privacy Act 1988 (consent to collect, APP 8
  overseas disclosure) and covered by the NZ Privacy Act 2020. Sign Supabase's data processing
  agreement.
- **Privacy policy and "Your privacy":** both currently say data never leaves the phone. They
  must be rewritten before release (owner's wording, as before), and the in-app summary table
  updated on both platforms.
- **App Store:** privacy nutrition label changes (health data collected, linked to her). In-app
  account deletion (5.1.1(v)). Sign in with Apple is offered (D3), which also covers 4.8 for
  Google sign-in on iOS. Deleting an account must revoke her Apple tokens through Apple's REST
  API, so the server has to exchange and keep the authorisation code from her first Apple
  sign-in. Sign in with Apple on Android and Google on iOS use the web sign-in flow; check the
  SDKs' current support for each.
- **Apple Health and Health Connect data on the server (D2).** Both platforms have rules on what
  this data may be used for; quote them exactly from the current guidelines in the legal review,
  but in short:
  - **Apple (5.1.3):** HealthKit data can be used to benefit her directly, only with her
    permission, and never for advertising or data mining. The owner's use (D2) is insights
    shown back to her, which is that direct benefit. Studying data across users would be
    health research (informed consent plus ethics review board approval), and is ruled out.
  - **Google Play:** Health Connect data has its own policy (declared uses, limited use,
    transfer limits) and a Play Console declaration. Backup and insights for her have to be
    declared uses.
  - **Australian Privacy Act:** the purpose of collection (backup, and insights for her) has to
    be in the notice she agrees to; any other use later would be a secondary use (APP 6).
  - **What this plan does:** separate consent for uploading health-platform data. It can be on
    the same screen as one clear choice, but kept distinct, revocable, and with the purpose
    stated. Revoking stops uploads and deletes the server copy. The analysis itself is not
    built here.
- **Passwords and recovery (D3):** recovery means sending email, so production needs its own
  email sender (Supabase's built-in one is for testing only, re-check its limits) on a domain
  we control, with SPF/DKIM set up. The reset link has to open the app (Universal Links on iOS,
  App Links on Android) or a small hosted page. New email accounts confirm their address
  before the first upload (owner, 28 Dec 2026, D3); the app keeps working on the phone meanwhile,
  so nothing she's doing waits on it (§5).
- **Google Play:** add `INTERNET`, redo the Data safety form, and provide a **web page** for
  account deletion requests (Play requires one for apps with accounts).
- **Encryption:** in transit (TLS) and Supabase's encryption at rest as the baseline. End-to-end
  encryption is a separate decision (D4): stronger privacy, but a lost phone without the key
  means lost data, which defeats the backup goal.
- **Deleting entries:** what she deletes is erased from the server at once. A marker holding
  only the record's id and when it was deleted stays, so her other phones hear about it, and goes
  when the account is deleted (§7).
- **Security:** row-level security on every table (`owner_id = auth.uid()`), only the public
  anon key in the apps, the service key only in Edge Functions, and policy tests that prove one
  account can't read another's rows.

---

## 7. Backend scope (summary; detail comes with the plan)

- **Projects:** dev now (`Keel`, D13); prod at P5 on a paid plan (free projects pause and have
  no point-in-time recovery), with point-in-time recovery on. No staging project.
- **Schema:** one table per synced record (§3), each with `id uuid` (client-generated),
  `owner_id`, `created_at`, `updated_at` (client, for last-write-wins), `deleted_at`, and a
  server-set change cursor (R3). `medication_logs`, `activity_logs` and `cycle_entries` also have
  `day date not null`, the date she logged each for (P1e); a phone sets its own `date` from it. SQL migrations in `supabase/migrations/`, applied to the
  dev project through the Supabase connection; integration and policy tests run there too (no
  local stack, owner, 28 Dec 2026).
- **Write path:** plain upserts through the Data API; a trigger enforces last-write-wins on
  the server, so two clients can't disagree on the rule (detail in §10).
- **Server functions:** a SQL function for per-table counts (migration verification); the
  `delete-account` Edge Function (her rows and auth user; the Apple token revoke comes in P3c);
  an `app_config` table for the minimum app version and the kill switch.
- **Tombstones are never purged (owner, 28 Dec 2026).** A delete empties the row on the server,
  keeping only its id and when it was deleted, so deleted content leaves the server at once.
  The marker stays until the account is deleted, so a phone that's been away for months still
  hears every delete. (Purging them would need every phone that missed a purge to download
  everything again and drop what the server no longer has, the hardest and least exercised path
  in the engine.)
- **Housekeeping:** audit of deletes, monitoring and alerts on error rates.

**Client scope (both platforms)**
- iOS: `SupabaseSyncProvider` behind `SyncProvider`; auth service replacing the local-only
  `AuthService` path; account screens; sync status in Settings. This adds Keel's **first
  third-party Swift package** (D7).
- Android: port the sync seam (R7), a Supabase client (D7), `INTERNET`, WorkManager for
  background retry, the same account screens.
- After every pull: reschedule medicine reminders and refresh anything derived (insights).

---

## 8. Phases (outline; the detailed build plan is §13)

| Phase | What | Ships to users? |
|---|---|---|
| P0 | Decisions (§9), Supabase projects in Sydney, legal review starts | No |
| P1 | Migration-ready release on both platforms, no networking (slices below) | Yes, as a normal update |
| P2 | Backend: schema, RLS, functions, policy tests, shared fixtures | No |
| P3 | Auth + sync on iOS, then Android, behind the server kill switch | Internal testers only |
| P4 | Existing-customer migration flow (§5), verified on real devices with real old data | Internal, then staged |
| P5 | Rollout: TestFlight and Play internal, then staged release; watch counts and errors | Yes |

P1 is worth shipping early on its own: it removes the data-wiping fallback (R1), which is a
risk to existing customers whether or not Supabase happens.

**P1 slices** (owner, D9: P1 first). R3 and R7 are sync-engine work with no effect in a
no-network release, so they move to P3. The order they're built in, and each one's test gate,
are in §13.2.

| Slice | Covers | Platforms |
|---|---|---|
| P1a | R1: never delete a store that fails to open. A broken health store is rebuilt from Apple Health; a main store that won't open is left untouched and she sees an honest screen with Try again, help, and a "start fresh" that keeps the old data aside | iOS, Android (Android turned out to have the same wipe, below) |
| P1b | R2: stable built-in symptom IDs + remap of existing links; D6 chip preferences as their own record | iOS + Android, shared fixture |
| P1c | R4: natural-key IDs for per-day records + merge of any duplicates already on the phone | iOS + Android, shared fixture |
| P1d | R5: device state split out of the profile | iOS + Android |
| P1e | R6: day semantics proven with shared fixtures across time zones | iOS + Android |
| P1f | Real schema versions and migration stages from here on (every P1 schema change gets one), and upgrade tests that open stores from earlier builds | iOS + Android |

**P1a outcome, iOS (2 Dec 2026, commit 4a39819, in 1.0.1 build 61).** Reproduced first on the
simulator with the shipped code: damaging only the health store took the main store from 7
check-ins to 0 (log: "Rebuilding the local store(s)"). Fixed in `KeelSchema.openStores` +
`StoreOpening` (pure, tested) + `AppLaunch` / `StoreRecoveryView`:
- A failed open rebuilds only the health store and retries; the main store is never deleted.
  Trade-off: when the main store is the real problem, the health copy is rebuilt for nothing
  (Apple Health re-imports the last 365 days), because SwiftData's error doesn't say which
  store failed.
- If it still won't open she sees "Keel can't open your entries" (storage wording when the
  phone is nearly full) with Try again, Email support and Start fresh (moves both stores to
  "Set aside/<date>", never deletes). It retries by itself when she comes back to the app or
  unlocks the phone. A first version retried only on `.active`, which a system alert blocks;
  caught on the simulator and fixed.
- Verified on the simulator, Debug and Release: damaged health store keeps all 7 check-ins
  and onboarding; damaged main store shows the screen with every main store file unchanged
  byte for byte; restoring the file while the screen is up and returning to the app opens
  Home with her entries. 11 new tests in `StoreOpeningTests`; full suite 389 passing.
- Not verified: the low-storage wording on screen (a full disk can't be produced on the
  simulator; the decision is unit tested and the failure was reproduced with the macOS
  probe); tapping Start fresh and its dialog (no taps on this simulator; the move itself is
  unit tested); the unlock retry (simulator has no data protection).

**P1a outcome, Android (20 Dec 2026, commit fbc2136, in the versionCode 6 bundle).** The plan assumed Android
kept a database that wouldn't open (Room has no destructive fallback configured). It doesn't:
reproduced on the emulator (API 36, versionCode 5 code) by damaging keel-main.db's header with
seeded entries, AndroidX logged "deleting the database file" (`SupportSQLiteOpenHelper.Callback
.onCorruption`, below Room) and Keel opened at onboarding with everything gone. The same happens
if SQLite reports corruption mid-query. Fixed:
- `KeepCorruptFilesOpenHelperFactory` on both databases: a corrupt file is kept as it is and the
  open fails.
- `StoreOpener` + pure `StoreOpening` open both at launch. Android opens them separately, so
  unlike iOS it knows which failed: only a failed health database is rebuilt (Health Connect
  refills it on the next sync), and a failure of her records never touches the health database.
- `AppLaunch` + `StoreRecoveryScreen`: the iOS screen and wording ("iPhone" to "phone", four
  entries awaiting the owner in `platform-substitutions.json`); Try again, coming back to Keel
  retries, Start fresh moves both databases to `databases/Set aside/<date>`. Receivers, the daily
  job and reminder taps do nothing while the databases are closed, instead of crashing.
- "Delete all my data" now also removes set-aside copies (Android only; iOS still leaves its
  "Set aside" folder, a follow-up).
- Verified on the emulator, debug build: damaged main database shows the screen; Try again with
  it still damaged shows "Still not opening"; repairing the header and returning to Keel opens
  Home with all 8 check-ins and both medicines; a damaged health database (no `-wal`) is rebuilt
  and Home opens with her entries; Start fresh asks, then opens empty with the damaged file in
  Set aside byte for byte; low-storage wording and dark mode through the debug preview.
- Unlike iOS, the files aren't byte for byte unchanged after a failed open when a `-wal` exists:
  SQLite folds it into the file and removes it. Checked on the emulator (header repaired on the
  Mac: 8 of 8 check-ins, 2 of 2 medicines) and in `StoreOpenerTests`: no record is lost.
- 25 new tests (`StoreOpeningTests` 9, `StoreOpenerTests` 7, `AppLaunchTests` 4,
  `StoreRecoveryScreenTests` 5); the regression test fails without the factory.
- Not verified: the low-storage case for real (an emulator can't be filled reliably; the decision
  is unit tested), a real phone, and API 28.

**P1h outcome (21 Dec 2026, done).** What it delivered:
- **Baseline:** iOS 419 tests on `ca7de3e` (one intermittent failure, below), Android 817.
  Now iOS 433 and Android 827, all passing.
- **Feature inventory:** `docs/feature-inventory.md`. Every feature from F01 to F21 has
  automated tests on both platforms. Thin spots are listed: on iOS, Home's 7-day strips,
  Reports, mood icons and colour mode have no test, and editing an Activities amount is
  untested (R10, P1g).
- **Golden backup:** `fixtures/sync/golden.keelbackup` (`android/tools/ios-backup/run.sh
  golden`). Both suites restore it and export it unchanged (iOS `SharedFixtureTests`, Android
  `GoldenBackupTests`). The comparison was checked to fail when it should, and also catches
  duplicate ids, rows without one, changed row counts and a changed format version. Its records
  were checked against what today's code writes (moved and hidden chips waiting to upload,
  unticked doses as tombstones, a deleted medicine with live doses, the schedule columns both
  apps fill), and it includes rows that share a per-day key (R4, R10) for P1c.
- **Today's behaviour, recorded:** restore keeps this phone's onboarding and Health connection
  on both platforms (existing tests). Restoring in another time zone, and changing time zone while
  using Keel, were untested and are now recorded (next list).
- **iOS has the shared-fixture test** Android was waiting on: it restores Android's export.
- **In the real app:** the iOS `-uitBackupRoundtrip` probe on the simulator kept an untracked,
  auto-logged medicine's settings through export and restore (the stop date is covered by unit
  tests only). The iOS Release build compiles and launches. Android has no app code change.
- **Reviewed** by a separate session on 21 Dec 2026; its findings were fixed (the comparison's
  gaps, the golden's shapes, the time zone wording, two store-test checks).
- **Upgrade fixtures (L3):** `fixtures/upgrade/ios/<build>/` for builds 53 to 61 and
  `fixtures/upgrade/android/<versionCode>/` for 2 to 6, made by `tools/upgrade-fixtures/` (see its
  README): each shipped build, built from its commit with today's tools, restored the golden,
  launched again and exported; the store files are as the app left them, write-ahead log
  included. iOS `UpgradeFixtureTests` and Android `UpgradeFixtureTests` open every one with
  today's code and find nothing lost (fields today's format added may appear). Both fail, listing
  the lost records, when a fixture's write-ahead log is hidden. Every build behaved the same:
  the stored insight is worked out again at launch, and iOS marked every record synced (R14).

Found:
- **iOS backups dropped three medicine settings:** tracked, auto-log, and the stop date (port
  decision D1, deferred in October). A restore reset them. Fixed on iOS with a regression test
  that failed first; older archives get the defaults.
- **Restoring in another time zone moves days (for P1e).** Restore sets some records to the
  start of their day in the phone's zone, so on a phone in a zone behind the one the backup was
  made in they move to the day before: activities and Health readings on iOS, only Health
  readings on Android. Brisbane does it during Sydney's daylight saving; Perth would all year.
  Check-ins, cycle entries and doses keep their time on both. Written down as tests on both
  platforms; not changed. (Changed in P1e, below.)
- **Changing time zone while using Keel moves or hides days (for P1e).** Doses, period days and
  activities are stored as the start of the local day she logged them on and read by the day they
  fall on where the phone is now. After flying west (Sydney to Perth) a dose and a period day read
  as the day before on both platforms, and auto-log logs that day's dose a second time; an eating
  answer moves too on iOS. Android looks activities (her sleep entry, eating answers) up at the
  exact start of the day, so after a flight either way they show on no day, and saving that day
  again adds a second row. Flying east, doses and period days stay put. Recorded as tests on both
  platforms (`TimeZoneChangeTests`); not changed. (Changed in P1e, below.)
- **Every iPhone marks her records synced though nothing was sent (R14, §4).** Found making the
  build 53 fixture. The upgrade must queue every row whatever its status says.
- **The intermittent iOS failure** was the test, not the app. `testMainStoreThatWontOpenIsNeverDeleted`
  failed 17 of 60 runs: a released container finished closing (folding its write-ahead log into
  the store) after the test had damaged the file. Over 40 diagnostic runs, the failed open
  changed nothing and the entry was always recoverable. The test now waits for the close (480
  of 480 passed). A new iOS test proves entries still in the write-ahead log survive a failed
  open, as Android's does.

P1h is done (21 Dec 2026). Its gate: every feature has automated tests on both platforms, the
golden restores and exports unchanged on both, every upgrade fixture opens with nothing lost, and
today's behaviour is written down where later slices change it.

**P1f outcome (22 Dec 2026, done).**
- **Upgrade fixtures for iOS builds 50 to 52** (the older store shape): today's code opens all 11
  iOS builds (50 to 61) and all 5 Android ones with nothing lost. The one thing let go is
  generated text: builds 50 to 52 wrote a daily reflection at launch, which today's app deletes on
  purpose. Builds 50 to 52 also lacked fields the golden has (alcohol, her background, the
  medicine settings), so those never reached their stores.
- **iOS schema snapshot:** `SchemaVersionTests` compares each version's models with
  `fixtures/schema/ios/<version>.txt` (14 entities in 1.0.0), checks every version after the first
  has a stage, and that the live models are the newest version. A throwaway optional field on
  `CheckIn` failed it (then reverted); the upgrade test alone can't catch that, because an in-place
  change still opens. The `KeelSchemaV1` comment, which said additive fields migrate inside a
  version, now gives the rule and the steps for the first new version.
- **Android:** a `MIGRATIONS` list on both databases (empty: version 1 is all that's shipped),
  and `SchemaVersionTests` checks every version has its committed schema and a step from the one
  before. A throwaway column at version 1 made every fixture fail to open in `UpgradeFixtureTests`
  (Room: "changed schema but forgot to update the version number"), then reverted. Room's
  `MigrationTestHelper` comes with the first real migration; until a version 2 exists it has
  nothing to run.
- **The first new version** (likely P1d) does the freeze in `KeelSchemaV1`'s comment: V1 as today's
  models, V0 as builds 50 to 52's, and V2 for the change. (It came sooner: P1b, below.)
- iOS 437 and Android 829 tests pass. Not run on a device or emulator: nothing in P1f changes what
  the app does (Android's empty `MIGRATIONS` list is exercised by `UpgradeFixtureTests` and
  `StoreOpenerTests`, which open real database files through `MainDatabase.open`).


**P1b outcome (22 Dec 2026, done).**
- **Built-in ids (R2).** A built-in's id is a name-based UUID (version 5): SHA-1 of a fixed
  namespace and its catalog name (`SymptomCatalog.builtInID`, Android `builtInId`).
  `fixtures/sync/builtin-symptom-ids.json` lists all 54, plus the 6 earlier names. Python's own
  `uuid5` writes it (`tools/symptom-ids/make_ids.py`), so neither app checks itself, and both suites
  match it.
  - Fails first: two fresh stores gave every built-in a different id, on both platforms.
  - At every launch, a built-in without its id gets it. Two rows for one built-in become one,
    keeping the row changed last. A restore does the same to the backup's rows, so a backup from an
    earlier build or the other platform lands on the shared ids.
  - iOS links by relationship, so changing the id keeps every link. Android moves each link in the
    same transaction.
  - Neither `updatedAt` nor the sync status changes: this isn't her edit, and the first sync queues
    every row anyway (R14).
- **Her chip choices (D6)** are a new record, `SymptomChoice` (Android `symptom_choice`). There's
  one per built-in she moved or removed; the built-in's row shows its effect.
  - Fails first: a catalog update put a chip she had moved back in its catalog group, and lost
    the group of a chip under an earlier name.
  - Moving or removing a built-in now writes her choice (queued to upload) and leaves the row as
    reference data. Before, it marked the built-in pending, and built-ins are never uploaded. Her
    own symptoms work as before.
  - Choices are read from the rows at launch (stores from builds up to 1.0.1 and versionCode 6) and
    after a restore. The backup format is unchanged: its rows already carry how her chips look.
    Restored choices take the backup's owner, as its other records do.
  - Chip choices belong on the server as one row per built-in, not one per account (§7).
  - A future catalog change that moves a built-in to another group has to tell this step the old
    group, or a row still in it reads as one she moved (noted at `SymptomCatalog.version`).
- **The first schema change, so the P1f freeze happened here.**
  - iOS: `KeelSchemaV0` (builds 50 to 52) and `KeelSchemaV1` (53 to 61) are frozen copies,
    written from the model sources at their commits. `KeelSchemaV2` (the live models,
    `SymptomChoice` added) follows them, with lightweight stages between. The frozen V1 matches
    P1f's recorded `1.0.0` shape exactly.
  - All 11 iOS fixtures open through the stages. Without V0 in the plan, builds 50 to 52 fail to
    open, as the P1f probe predicted.
  - Android: Room version 2 with `MIGRATION_1_2`, which makes the table from Room's exported SQL.
    The 5 Android fixtures open through it. With that SQL wrong (one column `NOT NULL`), they fail
    with Room's "Migration didn't properly handle". That's the check `MigrationTestHelper` would
    run, done on real shipped files instead, so `room-testing` isn't needed.
  - V2 on iOS and version 2 on Android stay open while P1 is built, until a build carrying them
    goes to TestFlight or Play.
- **The golden** now has built-ins on their shared ids, and a moved or hidden built-in as
  reference data, as 1.1.0 writes them. The old-id case is covered by the exports the shipped
  builds made (`fixtures/upgrade/*/*/export.keelbackup`). The committed Android export changed
  only in its built-in's id.
- **Real app, simulator and emulator:**
  - Build 61, and versionCode 6, each built from its commit. Each was given 5 check-ins (built-in
    and custom symptoms), Joint pain moved to Mood & self and Headache removed, through its own
    restore.
  - Then this build installed over it. Home, Stats (every symptom's day count), the check-in's
    quick chips and the More picker are the same before and after, on both.
  - The built-ins have their shared ids in the stores, both choices are recorded, and all 13 links
    resolve.
  - iOS was checked in Debug (a new `-uitPrintSymptoms` probe) and Release (the store read with
    `sqlite3`). The iOS chip row was compared as text (`-uitPrintQuickChips`), because the entry
    screen can't be scrolled from `simctl`; on Android it's a screenshot.
- Tests: iOS 452 and Android 844 pass, Android Lint passes.
- **For P3:**
  - Never upload built-in rows: their choices carry what's hers.
  - Rows a remap touched aren't re-queued: the R14 fix (queue everything before the first sync)
    covers them.
  - On the emulator, one `uiautomator` dump read as the recovery screen while screenshots showed
    Home. It was most likely a dump file left from an earlier session: the dumps were failing on a
    starved emulator, and no failed open was logged.


**P1c outcome (22 Dec 2026, done).**
- **The ids (R4).** A dose, an activity entry and a period day each get a name-based UUID
  (version 5) of their key (`NaturalKeys`, on both platforms):
  - `medication-log|<medicine id>|<day>|<slot>`
  - `activity-log|<activity>|<day>`
  - `cycle-entry|<type>|<day>`

  `<day>` is the calendar date as the phone reads it, and her account isn't in the key, so signing
  in never changes an id (the server keys rows by owner and id, §7). `fixtures/sync/natural-keys.json`
  is written by Python's `uuid5` (`tools/natural-keys/make_keys.py`), and both suites match it.
  Cycle entries weren't in R4 but are the same kind of record (one per day; unmarking a day on one
  phone left the other phone's row), so they're included.
- **Fails first, both platforms:**
  - Two phones logging the same dose, activity or period day made records with different ids.
  - Ticking a dose again after unticking it, or saving her sleep again after clearing it, added
    a second record beside the removed one.
- **Writes** go to the key's id. A record from before (removed, or on another day boundary after a
  time zone change) comes back onto the day being written. iOS's Activities screen and the
  check-in's sleep now write through `ActivityLogs`, moved out of the views unchanged otherwise.
  Editing an Activities amount still doesn't mark it for upload, and clearing an eating answer still
  deletes the row, so P1g's failing tests still stand.
- **Records from earlier builds** get their key's id at every launch and on restore. A record
  already on a name-based id keeps it even when its key would now give another day (she changed
  time zone), so ids never change once made. Version-5 ids are what mark them: every earlier id
  was random.
  - **The merge rule for two records with one key:** a live record beats a removed one, because
    the screens show the live one. Otherwise the one changed last is kept, then the one already on
    the id, then the lower id. The others are deleted, since nothing has uploaded them.
  - A dose whose medicine isn't there has no key and is left as it is.
  - Neither `updatedAt` nor the sync status changes; the R14 fix queues everything before the first
    sync.
- **Shipped builds:** every upgrade fixture holds the old golden's two duplicates (one dose twice,
  water twice on a day). All 11 iOS and 5 Android fixtures open with one record per key, and every
  other field is as the build left it (the upgrade tests run in Sydney time).
- **Reminders and auto-log:** a merged dose reads taken as before, so its reminder is skipped and
  auto-log logs nothing more (a test on each platform).
- **Time zones (for P1e).** Two results P1h recorded changed, both being the duplicate R4 is about:
  - After flying west, auto-log logs Monday again onto the same record instead of a second one.
  - On Android, saving that night's sleep again updates the record instead of adding a row.

  In both cases the record moves to the new zone's day. Reads are unchanged: a dose still reads as
  the day before after flying west. `TimeZoneChangeTests` records the new results on both.
- **The golden** now has key ids and no duplicate keys, as 1.1.0 writes it. Its generator derives
  the ids independently, with Sydney days, and both suites restore and export it unchanged.
- **Real app, simulator and emulator:**
  - Build 61 and versionCode 6 were each built from their commit and given duplicates through their
    own restore:
    - today's dose logged twice;
    - yesterday's live on one phone and unticked on the other;
    - water and sleep each saved twice with different amounts;
    - a period day marked twice (light, then heavy).
  - Then this build installed over each. Home shows the dose once, before and after, and Stats
    ("taken on 2 of 30 days"), Cycle and the GP summary preview are the same.
  - After the update each store holds one record per key, all on key ids (iOS `-uitPrintRecords`,
    Android via `sqlite3`), with the kept copy as the rule says: water 5, sleep 7.5, heavy flow.
  - The one visible change: versionCode 6's Stats showed the older of the two sleep entries
    (6.5 hours) and now shows her later one (7.5), as iOS already did. Before, which duplicate a
    screen showed depended on read order.
- Tests: iOS 465 and Android 856 pass, Android Lint passes. The committed Android export changed
  only in the iPhone sample's 5 per-day ids.

**P1d outcome (22 Dec 2026, done).**
- **This phone's own record (R5).** Whether she finished onboarding here, and whether she connected
  Apple Health or Health Connect here, now live in a local-only record: `DeviceState` on iOS,
  `device_state` on Android. It has no owner, never syncs and isn't in a backup's records. It sits
  in her main store, so deleting the app or "Delete all my data" removes it and she onboards again.
  A restore leaves it as it is. The sync mode and cursors go here in P3 (§10).
  - iOS: a lightweight stage can't move a field from one model to another. So V2 keeps the
    profile's two fields under legacy names (`@Attribute(originalName:)`, which carries the stored
    values through), and the first launch moves them into `DeviceState` and clears them
    (`UserRepository.adoptDeviceState`). The legacy names mean a stale read doesn't compile. A
    custom migration stage could have moved them during the migration, but it couldn't be tested
    on iOS 17, which the app supports.
  - Android: version 2's migration step moves them in SQL and rebuilds `user_profile` without them.
  - Connected if any live profile said so, onboarded at the earliest date one held: what restore
    already decided.
  - Builds 50 to 52 kept the onboarded flag in the Keychain. That carry-over still runs, after the
    move.
- **The phone's details aren't stored any more.** Language, time zone, app and OS version and model
  were stamped onto the profile whenever she saved her details, so a synced profile would have
  swapped between her phones' values. Her region stays (§3).
  - A backup still writes these fields in the profile, so every build can read it. They now
    describe the phone making the export, at that moment (`ExportingPhone`), and a restore never
    takes them.
  - That's the one change to restore: before, the archive's phone details landed on her profile
    until she next saved her details. They're never shown, so nothing she sees changes.
  - Both suites' backup comparisons leave these fields out, as they do the archive's own
    `exportedAt` and `appVersion`. A test on each platform checks an export carries this phone's.
- **One profile per account (R12).** Every phone gives her profile the same id, a name-based UUID of
  `user-profile` (in `natural-keys.json`), so a second phone's profile is the same record. The
  server keys it by `(owner_id, id)` like every table, with `unique (owner_id)` (§7). This replaces
  R12's `profiles.id = owner_id`, which would have needed special mapping in both sync engines.
  - Profiles from earlier builds move to it at launch and on restore. If there are several (an
    archive can bring more than one), the one the app shows is kept: a live one over a removed one,
    then the oldest. `updatedAt` and the sync status stay as they were.
  - Connecting Health and finishing onboarding no longer create a profile when there isn't one;
    they don't need it now.
- **What the new tests pin down.** Each of these was true of the code before (read from it; the
  tests call the new API, so they weren't run against it):
  - connecting Health or finishing onboarding marked her profile for upload, so the next sync would
    have sent this phone's state to her other phones;
  - each phone gave her profile its own random id;
  - the profile's sync record carried the Health connection and the phone's details.

  A test also plays the R5 case through: her profile arrives on a new phone, which still onboards
  and asks about Apple Health, and its onboarding updates that profile instead of adding one.
- **Shipped builds:** every iOS fixture (11 builds) and Android fixture (5) opens onboarded, with
  its connection as it was, and still so on the next launch. The fixtures were all made
  disconnected, so each also opens with the connection switched on in the file first. Builds 50 to
  52 take the Keychain path (its UserDefaults copy in the test: the simulator has no Keychain).
- **Real app:**
  - iOS build 61 and Android versionCode 6, each restored from the golden (onboarded) with Apple
    Health or Health Connect switched on, then today's build installed over them.
  - Before and after: Home opens, not the welcome screen. More > Profile shows the same details
    (Mischa R, 49, mobile, email). Apple Health and Health Connect still say Connected.
  - After: one profile, moved from its random id to the fixed one, with every field, `updatedAt`
    and the sync status unchanged. The device record holds the build's onboarding date and
    connection. The profile's phone-detail columns are gone (iOS probe `-uitPrintProfile` and
    `sqlite3`, Android `sqlite3`). An iOS Release build gave the same, and a fresh install still
    starts at the welcome screen.
  - On the emulator, versionCode 6's "Update Health Connect access?" offer, answered without
    granting anything, recorded the install as disconnected. The connection had been set in the
    file with no real grant behind it, so that's the shipped build behaving correctly; it was set
    again before the update.
- Tests: iOS 481 and Android 869 pass; Android `check` (its unit tests, and Lint) passes. (This
  said "both variants' tests" until P1e found AGP only makes unit test tasks for debug.)
  Room's version 2 gains `device_state` and loses 7 profile columns, and iOS V2's recorded shape
  (`2.0.0.txt`) changes likewise; neither has shipped. The golden changed only in the profile's id,
  and the committed Android export in the profile's id and phone fields.
- **Not verified:** real phones, and the builds 50 to 52 Keychain path on a simulator (the unsigned
  simulator has no Keychain; the unit test uses the UserDefaults copy).

**P1e outcome (22 Dec 2026, done).**
- **What the fixture found (R6).** Both apps stored a dose, an activity and a period day as the
  moment her day started where the phone was, and worked the day out again from that moment in
  the zone the phone is in now. One phone in one zone agrees with itself, but:
  - two phones in different zones show the same entry on different days, and give it different
    ids when they key it again (a restore);
  - after a flight west, entries moved to the day before and auto-log logged the day again; her
    sleep entry, which both apps look up at the exact start of the day (the iOS check-in too, which
    P1h didn't record), showed on no day after a flight either way;
  - the apps disagreed with each other too: iOS wrote the day in an id in the phone's own calendar
    (an iPhone set to the Buddhist calendar wrote 5 Oct 2026 as 2569-10-05, the Japanese one as
    0008-10-05), Android always in the Gregorian one. A P1c bug; its regression test failed first
    (105 failures).
- **The owner's decision (22 Dec 2026):** an entry stays on the day she logged it for, on every
  phone and in every zone. Check-ins don't change: a check-in is a moment, and shows on the day it
  falls on where the phone is.
- **The fix:**
  - Each `MedicationLog`, `ActivityLog` and `CycleEntry` carries `day` (yyyy-MM-dd, Gregorian),
    set when she logs it. Its id comes from it, as before.
  - `date` stays, as where that day starts on this phone, so every screen still finds entries the
    way it did and none changed. `EntryDays.keepOnTheirDays` (iOS) and
    `EntryDaysDao.keepOnTheirDays` (Android) move each date to the start of its day in the current
    zone: at launch, when she comes back to the app, and when the zone changes while it's open
    (iOS `NSSystemTimeZoneDidChange`; Android's `RescheduleReceiver`, which Android wakes for a
    time zone change even with Keel closed). `updatedAt` and the sync status don't change.
  - Backups carry `day`, and a restore keeps it, at the start of that day on the restoring phone.
    The server gets `day date not null` on the three tables (§7). The iOS sync mapping pushes and
    pulls it (Android has no sync engine yet, R7).
  - Records from earlier builds have no day. Every build stored the start of the day in the zone
    the phone was in, so the day is worked out from the date: the day it starts where the phone
    is, or else the day it starts at the one UTC offset from -10:00 to +13:45 where it's midnight
    (wrong only for a few small Pacific islands). So an update first opened in another zone, or a
    1.0.x backup restored in one, keeps her days. Found on the emulator: the first version took
    the day the date falls on where the phone is, which made a flight's shift permanent (versionCode
    6 updated in Los Angeles moved that day's Sydney doses to the day before; 1.0.x would have put
    them back once she was home).
  - iOS V2 and Room's version 2 gain the column (neither has shipped); Android's version 2 step
    adds it, empty until the launch step fills it.
- **The fixture:** `fixtures/sync/days.json` (`tools/days/make_days.py`, Python's zoneinfo). 21
  moments in 7 zones (Sydney, Adelaide's half hour, Perth, Auckland, London, Los Angeles, and
  Havana, where a day can start at 1 am), daylight saving changes both ways, and a second either
  side of midnight. Each has its day, where that day starts in every zone, and the day a check-in
  at that moment shows on in every zone; 5 more cases cover the earlier-build rule's edges. Both
  suites check every case's day and start; that every kind of entry, logged through the app's own
  code, keeps its day and key id in every zone and isn't on the days either side; check-ins; and
  earlier builds' records. iOS also checks every calendar the phone can show, and a sync from
  Sydney to Los Angeles and back through its sync mapping.
- **What changes for her:** after a flight nothing moves, auto-log doesn't log a day twice, and her
  sleep entry stays. A restore in another zone keeps every day. A Health reading restored in
  another zone still moves to the day before: imports are this phone's, read again from Health,
  and aren't day-keyed records.
- **For the owner, about restore.** Beyond keeping days in new backups, two things changed (the
  question said older backups would work as today): a 1.0.x backup now keeps each entry on the day
  it was logged, by the rule above, where before it took the day each date fell on here; and a
  restored dose's or period day's stored time is the start of its day here, not the archive's.
  Both make what she sees the day she logged. Restoring where the backup was made is unchanged.
- **Real app:**
  - iOS simulator: the golden restored in Sydney, then launched in Los Angeles. The P1d build
    showed every entry a day early (`-uitPrintRecords`), and that day's auto-logged gel doses as
    the day before's, so Home showed the gel not taken. Today's build: all 24 on their days
    (`onTheirDays=24/24`), and Home shows it taken. A Release build gave the same (sqlite3: all 24
    at the start of their days in Los Angeles).
  - Android emulator, with the zone changed while Keel was open: the P1d build left every date at
    Sydney's midnight, and Home showed the gel not taken; today's build moved all 24 to Los Angeles
    midnights within seconds, before Keel was reopened, and Home shows it taken. versionCode 6,
    built from its commit, restored the golden in Sydney and was updated to today's build in Los
    Angeles: the version 2 step ran, all 24 kept their Sydney days at the start of those days in
    Los Angeles, and the gel shows taken.
  - The release APK has the same 26 permissions and no `INTERNET`.
- Tests: iOS 494 and Android 877 pass; Android `check` (its unit tests and Lint) passes. The golden
  gained only the 22 `day` fields. The committed Android export changed in the 1.0.x iPhone
  sample's days, dates and ids (its Sydney days are now kept on the UTC test phone). iOS V2's
  recorded shape and Room's version 2 each gain three `day` columns.
- **Not verified:** real phones; on the iOS simulator, a zone change while the app is open (the
  simulator follows the Mac's zone; the handler is unit-tested); a shipped iOS build updated on the
  simulator in another zone (unit-tested on all 11 shipped stores, opened in Perth).

**P1g outcome (22 Dec 2026, done).**
- **R10's three writes:**
  - Changing an amount on Activities didn't mark the row, so the edit would never have uploaded.
    Since P1c the screen writes through `ActivityLogs.setAmount`, which now marks it.
  - The Activities screen and the check-in's sleep inserted rows themselves; P1c already routed
    both through `ActivityLogs`, and the guard below keeps it that way.
  - Clearing an eating answer deleted the row, so her other phones would never have heard. It's
    a tombstone now, and answering again brings the same record back. Android did the same (§4
    said its repositories always soft-delete; this one didn't), and is fixed the same way. Every
    reader of these rows already skipped removed ones.
- **Found on the way:** the iOS symptom picker renamed her symptom in the view; it goes through
  `SymptomRepository.rename` now, which on both platforms leaves a built-in's name alone (it's the
  catalog key its id comes from). "Delete all my data" and the removal of earlier builds' generated
  text moved from `AppEnvironment` into `Keel/Persistence/RecordEraser`, as Android has it. On
  Android the app layer reached a DAO for P1e's day step; it goes through `EntryDayRepository` now,
  and the unused `ActivityLogDao.delete` is gone.
- **Fails first:** both R10 tests failed on the P1e code (the edit stayed synced with its old
  `updatedAt`; the cleared answer left no row), and Android's eating test failed on its old
  behaviour.
- **L2, both platforms (`WritePathTests`):** from rows as they'd be after an upload, every
  repository write to her profile, check-ins and their symptoms, her own symptoms and chip
  choices, period days, medicines and doses, and activities and eating answers leaves the row
  pending with a newer `updatedAt`, and every removal a tombstone. Removing one write's mark makes
  it fail.
- **The guard, both platforms (`WritePathGuardTests`):**
  - iOS: outside `Keel/Persistence/`, no code inserts or deletes through a model context or marks
    a record itself (`touch`, `softDelete`). Allowed, each with its reason: `BackupService` (a
    restore replaces every record; R11), `HealthIngestor` (Health imports) and `DebugHarness`.
    On the P1e code it flags 4 lines (the rename, and the two removals now in `RecordEraser`).
  - Android: outside core/data, no shipping code reaches a DAO or runs SQL. Allowed:
    `AppContainer`, which builds the repositories. The DAO names come from the databases, so a new
    DAO is covered.
  - Each was seen failing on a write planted in a real screen first (iOS `ActivitiesView`, Android
    `HomeModel`), and each checks itself against planted lines.
- **Still outright deletes, by design:** "Delete all my data" (not offered while she syncs, D12),
  a restore's replace (it merges while she syncs, R11), the id steps' merges of duplicates nothing
  has uploaded, and insights (they don't sync). Health imports are out of P1g: they sync through
  their own path later, and their removals get decided there.
- **Real app:**
  - iOS simulator, `-uitWritePathProbe` (the calls the screen's stepper and Yes chip make, from rows
    as if uploaded on 1 Jan 2026): on the P1e build the edited water stayed `synced` at 1 Jan and
    the cleared answer was gone; on today's build the water is `pendingUpload` with that moment's
    `updatedAt`, and the answer is a pending tombstone.
  - Android emulator, tapping the real Activities screen: Protein's Yes made the row, tapping it
    again cleared the chip on screen and left a pending tombstone with a newer `updatedAt`.
- Tests: iOS 505 and Android 888 pass; Android `check` passes. Two older tests that pinned the hard
  delete (`EatingLogTests` on both) now expect the tombstone.
- **Review and device pass before committing (22 Dec 2026).** A review of P1g and of P1b to P1e
  found three small things, fixed: the iOS day step now runs again after a failed pass; Android's
  guard ignores KDoc lines; `WritePathTests` clears the symptom catalog version it sets. Then both
  apps on the simulator and emulator:
  - iOS: every feature's screens (F01 to F18, F21) from the debug harness; the probes for a backup
    round trip (everything matched), per-day records, profile and this phone's state; build 59
    (the App Store's 1.0, confirmed 23 Dec) restored the golden and was updated to this build, with Home,
    Profile, Cycle and medicines as before and every record on its key id and day.
  - Android, tapping the real screens: ticking, unticking and ticking a dose again (one record,
    tombstone in between); a check-in with sleep; a period day; adding and renaming her own symptom
    (a built-in offers no rename); "Delete all my data" (nothing of hers left, back to onboarding);
    onboarding (profile on the fixed id, this phone's state written, Home on relaunch); export and
    restore through the file picker (the newer dose gone, everything else back on key ids and days).
  - That Android export restored on the iOS simulator in another zone: the same period days,
    check-in, symptoms and profile, and the Cycle screen reads the same on both.
  - The emulator showed "Keel isn't responding" on a fresh debug install while the Mac was busy
    (Gradle daemons, and polling the screen). The stacks are ordinary Compose and DataStore work on
    a starved emulator, the same ANRs were logged that morning before P1e and P1g, and they went
    away once the Mac was quiet; the release build showed none. One stack has the reminder
    top-up worker being scheduled on the main thread at startup, which is worth moving off it
    (from before P1, not changed here).
- **Not verified:** real phones; the iOS check calls the screen's functions rather than tapping it
  (there's no UI test target).

---

## 9. Decisions for the owner

D1 to D9 were answered by the owner on 2 Dec 2026, and D10 to D14 on 20 Dec 2026.

| # | Decision | Answer |
|---|---|---|
| D1 | Is an account required, or is sync opt-in with local-only kept? | **Opt-in**, and the process must be smooth with no interruption (§5). |
| D2 | Do Apple Health / Health Connect imports sync? | **Yes**, behind its own consent, for **insights shown back to her only** (never studied across users). |
| D3 | Sign-in methods | **Sign in with Apple, Google, and email and password with password recovery.** No email one-time code. **Changed 28 Dec 2026 (owner):** an email account confirms its address before the first upload (Supabase's Confirm email; Supabase has no confirm-later setting), and she keeps using the app on the phone meanwhile. This replaces "confirmed later; sign-out waits for a confirmed address". |
| D4 | End-to-end encryption? | **Not in this migration.** Sydney region, TLS, encryption at rest, RLS. |
| D5 | On sign-out, does the phone keep her data? | **Remove it from the phone**, with a clear warning first. |
| D6 | Her built-in symptom choices (moved, hidden chips): sync or per device? | **Sync**, as a small preferences row. |
| D7 | Official Supabase SDKs or a hand-written client? | **Official SDKs** (supabase-swift, supabase-kt). |
| D8 | Which customers exist today? | **1.0 is live on the App Store, roughly 30 users.** |
| D9 | Ship P1 (migration-ready, no networking) first? | **Yes, first.** Started 2 Dec 2026 (§8). |
| D10 | Can someone who syncs go back to local-only and keep everything on this phone? | **Yes (owner, 20 Dec 2026).** "Stop syncing" keeps her data on this phone, deletes the server copy and the account, and returns to local-only. This is separate from sign-out (D5), which removes data from the phone. |
| D11 | Restoring a `.keelbackup` while syncing | **Merge (owner, 20 Dec 2026).** Rows in the file are added or updated everywhere; nothing is deleted on her other devices. The local-only restore (replace everything on this phone) stays as it is. **Newest wins (owner, 31 Dec 2026):** a record in the file replaces hers only if the file's copy is newer, so anything she changed or deleted after making the backup stays as it is now, the same rule as two phones merging (S20). |
| D12 | "Delete all my data" while syncing | **Not offered while syncing (owner, 20 Dec 2026).** Settings shows Delete all my data only in local-only mode. Someone who syncs sees Delete account instead (F22, which both stores require), and it removes everything (D14). |
| D14 | Does Delete account also clear this phone? | **Yes (owner, 20 Dec 2026).** A complete fresh start: the account, the server copy and this phone's data (records, reminders, app lock, preferences), back to onboarding as Delete all my data does today. It needs a connection to delete the server copy, and says so honestly when there isn't one. "Stop syncing" (D10) covers deleting the account while keeping the data on the phone. |
| D13 | Which Supabase organisation and projects? | **Answered (owner, 20 Dec 2026): Keel is the dev project; prod is created at P5 on a paid plan with point-in-time recovery, in the same organisation.** The organisation is **TRY Keel Pty Ltd** (`hxiyeatgglvxmnxuwhle`), on the Free plan. It has one project, **Keel** (ref `fvhivsajpszuoxhatquy`), in Sydney (`ap-southeast-2`), created 3 Dec 2026, with no Edge Functions. **Still open:** the DPA. On 20 Dec its database was empty: no tables in `public`, no migrations, no users (only Supabase's own auth, storage, realtime and vault tables). Early queries that day timed out while the project reported healthy; a retry worked. Nothing was created or changed. |

---

## 10. Architecture: where the abstraction goes (13 Dec 2026)

**Recommendation: put the seam below the repositories, at sync.** Screens and repositories stay
as they are and keep reading and writing the local store in both modes. Supabase sits behind two
small interfaces that only the sync engine and the account screens use.

```
Screens (SwiftUI / Compose)      unchanged; read the local store only
Repositories                     unchanged API; every write marks its row pending (R10)
Local store (SwiftData / Room)   the source of truth, in local-only and in synced mode
------------------------------------ seam ------------------------------------
SyncEngine        backend-neutral: outbox, order, batches, checkpoints, apply, verify
  SyncProvider    Noop (local-only) | Fake (tests) | Supabase
AccountProvider   Local (local-only) | Fake (tests) | Supabase
SyncMode          localOnly > connecting > uploading > syncing <> paused
```

**Why here**
1. **Local-only is the same app.** In local-only mode the engine never starts and the provider
   is `Noop`. Every screen and repository runs the same code in both modes, so today's tests
   (419 on iOS; 83 test files on Android) keep covering every feature in both, and sync is
   tested separately (§12).
2. **Offline and failure cost nothing.** Nothing on screen waits on the network. A down server,
   no signal or the kill switch only delay uploads.
3. **Supabase stays in two classes per platform.** Both official SDKs have a breaking major in
   public alpha right now: supabase-swift v3 (25 Nov 2026) and supabase-kt v4, which moves to
   `io.supabase` (1 Dec 2026). With the SDKs behind `SyncProvider` and `AccountProvider`, either
   upgrade stays contained, and a `FakeSyncProvider` tests the engine quickly with no network.
4. **Most of it exists.** Every synced row on both platforms already carries the envelope (`id`,
   `ownerID`, `createdAt`, `updatedAt`, `deletedAt`, `syncStatusRaw`), and both platforms'
   repositories soft-delete. iOS already has `RemoteRecord`, `RemoteMapping`, `RemoteApplier`,
   `SyncProvider` and `OwnershipMigration`. Neither platform filters local reads by owner, so
   re-stamping ownership changes nothing on screen.

**Rejected:** repository interfaces with a Supabase-backed implementation, where screens read
from the server. Every screen would then depend on the network, local-only would break, and
every feature would need testing twice.

**Where the code goes**

| Piece | iOS | Android |
|---|---|---|
| Envelope, mapping | Keep `Syncable`, `RemoteRecord`, `RemoteMapping` (minus device fields, R5) | Port into a new `:core:sync` module |
| Engine | Rework `SyncEngine` (R8, R13) | Port into `:core:sync`; WorkManager for background retry |
| Transport | `SyncProvider`, reshaped: paged pull by server cursor, push returns per-row results. `NoopSyncProvider`; `FakeSyncProvider` for tests. Delete `CloudKitSyncProvider` and `CloudKitDebugProbe` | Same interface in `:core:sync`; the fake in test fixtures |
| Accounts | New `AccountProvider` protocol. `AuthService` keeps owning the owner id and gains the account id | Same, alongside `LocalIdentity` |
| Mode, cursors, checkpoints | In the local-only device record from R5 (`DeviceState`, P1d), not UserDefaults, so they reset with the data | Same, in Room (`device_state`) |
| Supabase | Only in `Keel/Persistence/Sync/Supabase/`. A guard test fails if any other file imports Supabase | Only in `:core:supabase`; Gradle stops feature modules from seeing it. Its manifest brings `INTERNET` |
| After a pull | Reschedule medicine reminders and refresh insights (`refreshMedicationReminders`, `insights.refreshDerived`) | Same (`KeelReminders`, `InsightRepository`) |

**Server side: one contract, two clients**
- `supabase/` at the repo root: `migrations/`, `tests/` (pgTAP), `functions/`. They're applied
  to the dev project through Supabase's Management API (the connection Claude uses), with no
  CLI and no local stack (owner, 28 Dec 2026). Auth settings live in the dashboard, and
  `supabase/README.md` lists the ones Keel relies on (Confirm email on). Prod gets the same
  files at P5 another way, because that connection never reaches prod.
- One typed table per synced record (§3), with snake_case columns. Envelope: `id uuid` (set by
  the client), `owner_id uuid` referencing `auth.users` on delete cascade, `created_at`,
  `updated_at` (client clock, for last-write-wins), `deleted_at`, `server_seq bigint`.
- **Timestamps are UTC to the millisecond**, on the wire and on the server (`timestamptz(3)`).
  iOS keeps fractions of a second, Android nanoseconds, Postgres microseconds and iOS backups
  whole seconds, and last-write-wins and R8's check compare these values. Each app rounds to
  milliseconds before it compares or sends, so a value that comes back from the server is the
  one it sent. The contract fixtures include timestamps that would otherwise round differently.
- **Forgiving of newer apps:** no strict checks on enum-like columns (mood, flow level, pathway),
  and every column added later is optional, so the server never refuses a newer app's value and
  an older app's update never clears a newer field.
- **Primary key `(owner_id, id)`** on every table, not `id` alone. The same backup restored into
  two accounts carries the same UUIDs, and per-day and built-in-related ids come from keys without
  her account in them (P1b, P1c), so two accounts can hold the same id. Upserts conflict on
  `(owner_id, id)`.
- **Write path:** plain upserts and selects through the Data API; no custom RPC.
  - A `before insert or update` trigger takes a per-account advisory lock.
  - It drops an update whose `updated_at` is older than the stored row's. An equal one is
    accepted, so a retried upload goes through (S2). Last-write-wins is decided on the server,
    so the two clients can't disagree.
  - An `updated_at` more than 5 minutes ahead of the server's clock is set to the server's time,
    so a phone whose clock is far ahead can't win every conflict for ever. The push result
    returns the stored value, and the phone keeps it.
  - A row that arrives with `deleted_at` set is emptied: the trigger keeps the envelope (id,
    owner, times, `server_seq`) and clears every other column, which is nullable for that
    reason. Tombstones are never purged (§7). Undoing a delete (a dose ticked again) sends the
    whole row, newer, and fills it again.
  - It assigns `server_seq`. With the lock held, her rows commit in `server_seq` order, so
    "pull everything after my cursor" never skips a row (R3).
  - The trigger functions live in a schema the Data API doesn't expose (`private`), and
    `server_seq` comes from a sequence only they use. Every table has an index on
    `(owner_id, server_seq)` for pulls. A pull page is at most 1,000 rows (the Data API's
    `max_rows`), and both apps' paged pulls respect it.
  - Tests write rows with the statement the Data API sends
    (`insert ... on conflict (owner_id, id) do update`), which runs both triggers, never with a
    plain update.
- **Access:**
  - RLS on every table: `to authenticated`, with `using` and `with check` on
    `owner_id = (select auth.uid())`.
  - No delete policy on her entries: clients only write tombstones. Hard deletes happen only in
    the delete-account function. The health tables are the
    exception: she can delete her own health rows, because turning the health consent off
    deletes the server copy (§6, S14).
  - Since 30 Oct 2026, new tables aren't exposed to the Data API automatically, so each
    migration grants `select, insert, update` to `authenticated` only (plus `delete` on the
    health tables), never `anon`. The one exception is `app_config`, which `anon` may read (it
    holds no personal data), so the Back up and sync screen can check the kill switch and the
    minimum version before she creates an account (owner, 28 Dec 2026).
- **Special tables:**
  - `profiles` has one row per account (R12): every phone gives it the same id (P1d), and
    `unique (owner_id)` holds it to one. Chip choices (D6) are one row per built-in she changed
    (`symptom_choices`, keyed by owner and the built-in's id), so moving one chip on one phone
    and removing another on a second keeps both; one row per account would lose one (P1b).
  - Health tables accept inserts, updates and deletes from the client and are never pulled.
    Turning the consent off deletes them (§6), and a health row removed on the phone is
    deleted on the server; they need no tombstones, because no phone pulls them. Each row is one measure on one day from one
    platform: its key is (measure, `day`, platform: Apple Health or Health Connect), and its id
    is a name-based UUID from that key, like P1c's per-day records. Re-importing or reinstalling
    updates the same row, two iPhones share one, and an iPhone and an Android phone keep one
    each. Like P1e's records, each carries its `day` (yyyy-MM-dd). The phones' health rows have
    random ids and no `day` today; P3a and P3b re-key them on the phone. That needs no
    migration-ready release, because nothing uploads health rows before then, and both apps can
    rebuild the health store from Apple Health or Health Connect.
  - An `app_config` row holds the kill switch and minimum version. The app reads it only from
    the Back up and sync screen and once she has opted in, never in local-only mode (§11).
- **Functions:**
  - A `security invoker` function returns her per-table counts (the migration check, §5 step 6):
    live rows and tombstones separately for each table, counted the way each app counts its
    own, and fixed in the contract fixtures.
  - The `delete-account` Edge Function holds the service key, on the server only. It deletes
    her rows and her auth user (P2), and revokes her Apple token (P3c). The revoke needs the
    token the server keeps from her first Sign in with Apple, in a table the Data API doesn't
    expose, and the Apple keys from P0.
  - Deletion tickets (P3c re-review): the phone sends a random ticket with the request and keeps
    it until the outcome is known; `delete-account` records its hash with the account id
    (`private.account_deletions`, 30 days, nothing of hers) before deleting. `deletion-status`
    (publishable key, no session) answers for a ticket whether its account is gone. It's the only
    definitive answer to a deletion whose reply was lost: the account's sessions go with it, and
    a revoked or merely unrenewable session looks the same from the phone.
- **Shared fixtures:** `fixtures/sync/<table>.json` holds the exact JSON each client must send
  and accept, for every table. Both clients' contract tests encode and decode them, and a pgTAP
  test inserts them into the real schema.

**SDK versions:** decided at the start of P3c.
- If they're out by then: supabase-swift 3.0.0 (needs Xcode 26; this Mac has Xcode 27.2) and
  supabase-kt 4.0.0. Otherwise the latest stable lines: supabase-swift 2.x and supabase-kt 3.x.
- Pinned exactly either way.
- Only the auth, Data API and Functions modules; no Realtime or Storage.

**Sign-in, checked in Supabase's docs on 13 Dec 2026**
- **Apple on iOS:** native, through `signInWithIdToken` with Apple's identity token and a nonce.
- **Google on Android:** Credential Manager's ID token into `loginWith(IDToken)`.
- **Google on iOS:** Google's SDK for the ID token, then the same call.
- **Apple on Android:** uses the web OAuth flow, and Apple requires that flow's client secret to
  be regenerated every 6 months. That's a recurring calendar task for whoever holds the Apple
  developer account.

## 11. Local-only mode and the upgrade

**Everyone is local-only after the update.** The update changes nothing she can see: no prompt,
no modal, no network. Opting in is always her choice, from More or a card she can dismiss (§5).

**What local-only guarantees (each one is a test in §12)**
- **No network requests at all.** The Supabase client is never created in local-only mode, not
  even to read the kill switch. The first request is when she continues on the Back up and sync
  screen (§5), so nothing reaches the server before she chooses to, not even her IP address.
  - iOS test: run the local-only suites and probes with a network layer that fails the test on
    any request.
  - Android test: the container test asserts the provider is `Noop` and no client exists.
- Every feature works exactly as it does today; the existing suites run unchanged.
- The update doesn't touch her data, reminders, app lock, settings or Health connection.
- **Android permission:** the release build gains `INTERNET` only when sync ships (P5). Until
  then `INTERNET` is only in internal builds, and Your privacy keeps describing what's true for
  each build.

**Opting in, from her side** (§5 covers what happens underneath)
1. **More > Back up and sync.** One screen says what's stored, where (Sydney), and that she can
   delete it any time. Apple Health / Health Connect data has its own switch.
2. She signs in with Apple, Google, or email and password.
3. She's straight back where she was: nothing to re-enter, no restart, no onboarding.
4. A quiet line in Settings says "Backing up…", then "Backed up" once the counts match.

**What "seamless" means, as checks**
- **Same record ids before and after.** Her medicine reminders keep working, because they're
  keyed by medicine id.
- **Safe if interrupted.** The ownership re-stamp is a single save, and the upload checkpoints
  after each batch. A killed app or lost signal resumes with no duplicates.
- **Real edit times kept.** The re-stamp keeps each row's `updatedAt` (R9), so a second phone
  merges by when things were really edited.
- **Nothing waits on the upload.** She can log entries during it, and those upload too (R8).
- **Merge, never replace.** If the account already has data (a second phone, or iPhone to
  Android), the two are merged (§5 step 5).
- **Device preferences stay put.** Settings, app lock, theme and reminder times stay as they
  were (§3).
- **New phone, same account:** her records arrive, and the phone asks only this phone's
  questions (Apple Health or Health Connect, notifications), never her profile again (R5).

**Leaving sync and deleting** (owner, 20 Dec 2026). Settings shows different options in each mode:

| Mode | Option | Her account | Server copy | This phone |
|---|---|---|---|---|
| Local-only | Delete all my data (as today) | None | None | Cleared |
| Syncing | Stop syncing (D10) | Deleted | Deleted | Kept; back to local-only |
| Syncing | Sign out (D5) | Kept | Kept | Her data removed |
| Syncing | Delete account (D12, D14) | Deleted | Deleted | Cleared |

## 12. Testing: every feature, on both platforms

Goal: prove nothing that exists today breaks, and nothing is missed by sync, on iOS and Android,
in both modes.

### 12.1 Feature inventory

`docs/feature-inventory.md` (written in P1h) has one row per feature, with an ID that tests,
scenarios and manual checklists refer to. The starting list, read from both apps on
13 Dec 2026:

| ID | Feature | Records it writes | Sync-relevant |
|---|---|---|---|
| F01 | Onboarding: welcome, right place, pathway, profile, Health, ready | Profile, device state | Yes (R5, R12) |
| F02 | Home: today, last 7 days of energy and sleep, medicine quick log | Medicine logs, activity logs | Yes |
| F03 | Check-in: mood, energy, symptoms with severity, notes, voice input, alcohol, sleep, eating | Check-ins, check-in symptoms, activity logs | Yes |
| F04 | Symptoms: built-ins, add custom, rename, archive, move and hide chips, quick-chip ranking, sensitive group | Symptoms, chip preferences | Yes (R2, D6) |
| F05 | Past entries: several a day, past dates, edit, delete | Check-ins, tombstones | Yes |
| F06 | Medicines and treatments: catalog picker, dose schedules (cycles, pumps, slots), auto-log, mark taken, stop, delete | Medications, medicine logs | Yes (R4) |
| F07 | Reminders: medicine reminders with Mark taken and Always mark taken, lifestyle reminders, the explainer, exact alarms (Android) | None synced; scheduled from medicines | Yes: reschedule after a pull |
| F08 | Cycle: log flow, timeline, next-period estimate gate, history, periods not applicable, imported flow | Cycle entries | Yes |
| F09 | Activities: week and month, amounts, eating | Activity logs | Yes (R10) |
| F10 | Patterns, insights, stats, Looking back, Reports | Insights (derived on the phone) | Refresh after a pull |
| F11 | GP Visit Summary: period, review, details, preview, PDF share | None (temporary files) | Reads synced data |
| F12 | Apple Health / Health Connect: connect, 365-day import, per-item switches, disconnect keeps imports, vitals | Health store | Yes: upload only, own consent (D2) |
| F13 | Profile and My background | Profile | Yes |
| F14 | Appearance: themes, colour mode, mood icons | Settings | No (device) |
| F15 | App lock: PIN and biometrics | Keychain / Keystore | No (device secret) |
| F16 | Backup and restore (`.keelbackup`, across platforms) | Everything | Yes (D11) |
| F17 | Delete all my data (local-only mode only, D12) | Everything | Hidden while syncing |
| F18 | Your privacy, About, Support and crisis resources, feedback email, share invite | None | Wording changes (§6) |
| F19 | Review prompt | Settings | No |
| F20 | Store recovery screen (iOS, P1a) | None | No |
| F21 | Permission explainers (notifications, Health) | Settings | No |
| F22 | New: back up and sync, sign in, sync status, stop syncing, sign out, delete account (clears the phone too, D14) | Account, mode | New |

For each feature, the inventory names:
- its iOS tests;
- its Android tests (through `android/docs/test-parity.md`);
- its probe or debug route;
- its manual steps.

A feature with no automated test gets one in P1h, before any sync code lands.

### 12.2 Seven layers

| Layer | What it proves | How | When |
|---|---|---|---|
| L1 Feature regression | Today's features still work | The existing suites, unchanged (iOS `KeelTests`, Android `./gradlew check`), plus the gap tests from 12.1, run in local-only mode and with the fake provider attached | Every change |
| L2 Write-path guard | Sync sees every write | For each synced model, every repository write leaves the row pending with a newer `updatedAt`, and deletes leave tombstones. A static guard catches inserts or deletes of synced models outside the persistence layer (R10) | P1g onwards |
| L3 Upgrade | Stores from shipped builds open with nothing lost | Store files saved from every shipped build (iOS 53 to 61, Android versionCodes 2 to 6), with the golden dataset restored into them. The new build opens each one, and its export must equal the golden | P1f and P1h, then every schema change |
| L4 Engine scenarios | The sync rules, without a network | The scenarios below, run against `FakeSyncProvider`, which applies last-write-wins and the cursor exactly as the SQL does. Same scenario names on both platforms | P3a, P3b |
| L5 Server | Schema, RLS, triggers, functions | pgTAP on the dev project, run through the Supabase connection: one account can't read or write another's rows; older updates are dropped; cursors never skip; delete-account leaves nothing. Advisors clean | P2 onwards |
| L6 Cross-platform end to end | iPhone, Android and the server agree | Restore the golden dataset (`fixtures/sync/golden.keelbackup`, every record type and edge case) on iOS, sync to the dev project, pull on a fresh Android install, and export. The export, minus device fields, must equal the golden. Then the other direction | P4 |
| L7 Real devices | What simulators can't show | A checklist per platform: Sign in with Apple, Google, the password reset link opening the app, background upload, killing the app mid-upload, airplane mode, Health consent, two real phones | P3c, P4, every release |

**Engine scenarios (L4, then against the dev project in P3c)**

| # | Scenario |
|---|---|
| S1 | First upload of a full store, starting with every row marked synced as on every iPhone today (R14); counts match |
| S2 | App killed mid-upload resumes with no duplicates |
| S3 | Offline edits upload later |
| S4 | An edit made during a push isn't lost (R8) |
| S5 | The same row edited on two devices: the later edit wins on both |
| S6 | A delete on one device reaches the other, and its reminders are cancelled |
| S7 | The same dose logged on two devices becomes one row (R4) |
| S8 | A new phone signing into an existing account: records arrive, device questions are asked, the profile isn't |
| S9 | A device whose clock is a day behind still pulls everything (R3) |
| S10 | Devices in different time zones agree on days (R6) |
| S11 | Kill switch on: nothing sent, nothing deleted, queue kept |
| S12 | Sign-out with unsent rows is blocked or confirmed (D5) |
| S13 | Deleting the account leaves nothing on the server and nothing on the phone, and returns to onboarding (D14); offline, it says it needs a connection and deletes nothing |
| S14 | Health consent off: no health rows sent. Turned off later: the server's health rows are deleted |
| S15 | Restore while syncing (D11) |
| S16 | Stop syncing keeps the data on the phone (D10) |
| S17 | Local-only makes no network requests |
| S18 | Medicine changes from the other device reschedule reminders |
| S19 | Built-in symptom links resolve on the other platform (R2) |
| S20 | The account's data and this phone's data merge with nothing lost |
| S21 | Settings shows Delete all my data only in local-only mode, and Delete account, Stop syncing and Sign out only while syncing (D12) |

**Where each scenario runs.** All 21 run against the fake provider in P3a and P3b (for S13 and
S14 that's the phone's side; P2's pgTAP tests cover the server's), then against the dev project
in P3c. S1, S2, S7, S8, S13 and S20 run again on real phones in P4.

**Mode matrix.** Each feature in 12.1 is checked in five modes:
1. Local-only, fresh install.
2. Local-only, after the upgrade.
3. Synced on one device.
4. Synced on two devices of the same platform.
5. Synced on an iPhone and an Android phone.

L1 to L3 cover the first two automatically. L4 and L6 cover the rest. L7 covers what needs real
accounts and devices.

## 13. Build plan

Each milestone ends when its test gate passes on both platforms (13.1), and is committed on its
own. The owner items (P0) run alongside.

### 13.1 How each milestone is tested (20 Dec 2026)

A milestone isn't done until its gate passes. Every gate has the same parts:

1. **Fails first.** The new tests are written before the change and seen to fail, or the bug is
   reproduced, as P1a's regression test was. A test that never failed proves nothing.
2. **Automated.** The full suites stay green on both platforms (iOS `KeelTests`, Android
   `./gradlew check`), plus the milestone's own tests. There's no CI, so the pass counts go in
   the commit message and the outcome note.
3. **The real app on the simulator and the emulator.** The milestone's behaviour is driven
   through the app (DebugHarness launch args on iOS, debug intents on Android), with
   screenshots for anything on screen. iOS also in a Release build; Android in a release build
   wherever the check doesn't need `run-as`.
4. **Real phones**, whenever the milestone ships to anyone or touches what simulators can't
   show.
5. **An outcome note** in this file, like P1a's in §8: what was verified, and plainly what
   wasn't.

Where a behaviour exists on both platforms, its tests share names and fixtures, and
`android/docs/test-parity.md` gets a row for each.

**Tooling the gates need (checked 20 Dec 2026)**

| Need | Today | Needed by |
|---|---|---|
| The Supabase connection (Management API) | Connected and limited to the dev project (checked 28 Dec 2026: `Keel`, running, Postgres 17). pgTAP 1.3.3 enabled on dev on 30 Dec 2026 (P0 spike). It applies migrations, runs SQL and the pgTAP tests, checks advisors and deploys Edge Functions, so no CLI is needed | P0 spike, P2 to P4 |
| Where the tests run | **The hosted dev project, no local stack (owner, 28 Dec 2026)**: no container engine or CLI to install. The tests share the dev database, so each undoes its own changes (pgTAP runs in a transaction that rolls back) and uses test accounts only. The connection returns only a script's last result, and pgTAP 1.3.3 keeps only counts, so the tests are test functions run by `runtests()`, which returns every line in one result (P0 spike). Since 30 Dec 2026 the test scripts run over the direct connection (`supabase/tests/node/pgtap.mjs`, the owner's choice), which doesn't ask the owner to confirm each run The two-connection test needs a direct database connection: a Node script (Node 20 is installed) with the database password | P0 spike, P2 to P4 |
| Stores from shipped builds (L3) | No git tags. Build-number commits: iOS 53 `72173df` to 61 `125b43d` (there was no 58); Android versionCode 2 `f6210c7` to 6 `2771810`. Android's Room schemas haven't changed since 23 Oct, before versionCode 2, so its fixtures differ in data, not schema. iOS has had `KeelSchemaV1` with an empty `KeelMigrationPlan` since the first commit. Old builds on both platforms have backup and restore, but no way to restore without tapping | P1h |
| Apps reaching dev | HTTPS to the dev project's address, so no cleartext or App Transport Security exception. Android debug and internal builds need `INTERNET`; release builds don't get it until P5. Supabase's built-in email sender has tight limits, so test accounts are created already confirmed | P0 spike, P3c, P4 |
| Real phones | An iPhone and an Android phone. Nothing on Android has been checked on a real phone yet (P1a was emulator only) | P1 exit, P3c, P4, P5 |

### 13.2 Milestones

**P0: owner and admin, starting now**
- D10 to D14 are answered (20 Dec 2026); D13: Keel is the dev project. Still to do: sign the DPA.
- Apple: a Services ID and key for Sign in with Apple, plus the 6-monthly secret for Android's
  web flow. Google Cloud: OAuth clients for web, iOS and Android.
- Email: a domain and an SMTP provider for confirmation and reset emails (§6).
- Legal review of §6, and the privacy policy rewrite.
- No local stack (decided 28 Dec 2026): P2 to P4 test against the hosted dev project (13.1).
  From the owner: the dev database password, for the two-connection test, kept outside the repo
  like the Play upload key.
- **Tooling spike, before P2. Gate:**
  - The Supabase connection reaches the dev project (checked 28 Dec 2026).
  - pgTAP is enabled on dev, one pgTAP test passes through the connection, and one deliberately
    wrong test fails.
  - A test account created already confirmed signs in through the Auth API and gets a session.
  - The REST endpoint answers from the Mac, from the iOS simulator (a DEBUG probe) and from the
    emulator (a debug build). The release bundle still has no `INTERNET`.
  - The two-connection script connects with the database password.

**Tooling spike outcome (30 Dec 2026): all five pass.**
- **The connection** sees one project, `Keel` (Sydney, Postgres 17.12), so nothing it does can
  reach prod.
- **pgTAP:**
  - Enabled in the `extensions` schema on dev. It's not a migration: prod doesn't need it, and
    P2's `supabase/README.md` records it.
  - A plain pgTAP script shows one line through the connection, so the tests are written as test
    functions that `runtests()` runs, in a transaction that rolls back.
  - Seen both ways. The passing test came back `ok`. The deliberately wrong one came back
    `not ok 2` with "have: 2, want: 3" and "Looks like you failed 1 test of 2".
  - Nothing was left on dev.
- **A test account created already confirmed:**
  - Made by SQL in `auth.users` and `auth.identities`, with its email confirmed, so no email was
    sent.
  - Signing in through the Auth API from the Mac returned 200 and a session (one hour, with a
    refresh token). `/auth/v1/user` with that session returned the same account, role
    `authenticated`. A wrong password got 400 `invalid_credentials`.
  - The account was removed afterwards. P2 keeps the SQL as a test helper for P3c's accounts.
- **REST, from three places:**
  - From the Mac, Auth's health check answered 200 (GoTrue v2.201.0). PostgREST answered a table
    path with 404 `PGRST205`, because there are no tables until P2.
  - The REST root refuses publishable keys (`UNAUTHORIZED_INVALID_API_KEY_TYPE`) and needs a
    secret key, so the probes don't ask it.
  - The iOS simulator (`-uitDevPing`, DEBUG) and the emulator (`uitDevPing`, a debug build) got the
    same two answers. Android's `INTERNET` is in the debug manifest only.
- **Release builds unchanged:**
  - Android: the release APK (1.1.0, versionCode 7) has the same 26 permissions, no `INTERNET`,
    and no dev address in its code. The debug APK has both. The 1.1.0 bundle from 23 Dec wasn't
    rebuilt.
  - iOS: a clean Release build has neither the dev address nor the probe; Debug has both.
- **Advisors:**
  - Performance: clean.
  - Security: two warnings, both about `public.rls_auto_enable()`. It's Supabase's event trigger
    that switches RLS on for each new table in `public`, made with the project. It's a security
    definer function that anyone can execute. Called over REST, it errors ("cannot display a value
    of type event_trigger"), and outside a `create table` it has nothing to act on.
  - For P2: revoke `EXECUTE` on it from `anon` and `authenticated`. Prod may not have it, so the
    migration checks first. P2's migrations switch RLS on themselves rather than relying on it.
- **Two connections at once** (`supabase/tests/node/connect.mjs`, Node with `pg` 8.23.1
  pinned): two separate database sessions open together, as `postgres`, with the password from
  `~/.keel/supabase-dev.env` (owner-only, outside the repo; the script never prints it).
  - Through Supabase's shared pooler in session mode, which keeps one database session per
    connection. The direct address is IPv6 only on the Free plan, and this Mac has no IPv6
    address.
  - TLS 1.3 from the Mac to the pooler, with the certificate checked against Supabase's published
    root CA (`prod-ca-2021.crt`, committed beside the script).
- **Tests:** iOS 505 and Android 888 pass; Android `check` passes.
- **Confirm email:** on; the owner checked the dashboard on 31 Dec 2026.
- **Not verified:** real phones reaching dev (P3c).

**P1: migration-ready release (no networking; ships as a normal update on both platforms)**

Order (changed 20 Dec 2026): P1a (done on both) → P1h → P1f → P1b → P1c → P1d → P1e → P1g.
P1h and P1f used to come last; they now come first. P1b to P1d change the schema, and proving
nothing was lost needs the stores from shipped builds, and the tests that open them, before the
first change lands.

**Versions (owner, 22 Dec 2026).**
- **Now:** P1a ships without waiting for the rest of P1, because the deletion it fixes can hit
  live users today. iOS 1.0.1 (build 61, on TestFlight) goes to the App Store; Android versionCode
  6 (1.0.0) goes to Play.
- **Android hasn't reached any user (owner, 23 Dec 2026).** Only testers have it (group C in
  §5), so versionCode 6 needn't go out on its own: 1.1.0 (versionCode 7) carries P1a too and can
  be Keel's first Android release. Room's migration from version 1 stays, for the testers.
- **iOS 1.0.1 (build 61) hasn't reached any user either (owner, 23 Dec 2026).** App Store users
  are on 1.0 (build 59), and 1.1.0 (build 62) brings them P1a with the rest of P1. Builds 60 and
  61 stay in the upgrade fixtures, for TestFlight testers.
- **1.1.0, on both platforms, is the finished P1:** P1b to P1g on top of P1a, P1h and P1f. It's
  the first release that changes how her data is stored on the phone. The same version string on
  both (iOS `MARKETING_VERSION`, Android `versionName`) so About, feedback emails and backups read
  alike. Set when the 1.1.0 release is built, with that build's number bump.
  **Set 23 Dec 2026:** iOS 1.1.0 build 62, Android 1.1.0 versionCode 7.
- **Sync needs 1.1.0 or later.** That's the "migration-ready release has run" condition (§5): the
  app offers Back up and sync only from 1.1.0, and the server's `app_config` holds the lowest app
  version allowed to sync, starting at 1.1.0, so a later format change can raise it.
- **The App Store's 1.0 is build 59 (owner, 23 Dec 2026).** So App Store users have the newer
  iOS store shape (V1, builds 53 onwards), not builds 50 to 52's. 1.1.0 opens build 59's store:
  `UpgradeFixtureTests` opens its fixture, and on the simulator build 59 with the golden restored
  was updated to the 1.1.0 code (§8, P1g's device pass).

- **P1a: done.** iOS in 1.0.1 build 61; Android in the versionCode 6 bundle (§8).

- **P1h, test foundation: done 21 Dec 2026** (outcome in §8)
  - `docs/feature-inventory.md`: F01 to F22 with each platform's tests, probe and manual steps,
    and a gap test for every feature that has none.
  - `fixtures/sync/golden.keelbackup`: every record type the format carries, with the edge
    cases (several check-ins a day, past dates, custom and archived symptoms, moved and hidden
    chips, each kind of dose schedule, stopped medicines, cycle entries, eating answers, manual
    sleep).
  - Upgrade fixtures: build each shipped build from its commit, restore the golden into it, and
    save its store files and its own export (`fixtures/upgrade/ios/<build>/`,
    `fixtures/upgrade/android/<versionCode>/`). The restore goes through a debug route added on a
    throwaway branch from that commit. A commit that won't build with today's tools is replaced
    by the nearest one that does, and the outcome note says which.
  - Today's behaviour, written down where later slices change it: what restore and onboarding do
    with the profile's device fields, and what happens to day-keyed records when the phone's
    time zone changes.
  - The baseline: test counts on both platforms.
  - **Gate:**
    - Every feature row names at least one automated test on each platform the feature exists
      on.
    - The golden restores and exports unchanged on both platforms (a test in each suite).
    - Every upgrade fixture opens in today's build, and its export matches the one that build
      saved. (The comparison is with each build's own export, not the golden, because older
      builds don't carry every field.)

- **P1f, schema versions: done 22 Dec 2026** (outcome in §8)
  - **What's on phones (checked 21 Dec 2026).**
    - iOS: two store shapes can update into today's app. Builds 50 to 52 share one; builds 53 to
      61 share today's, because no stored field changed in between (`git diff` of `Keel/Models`).
      Build 53 added alcohol, imported flow, the hysterectomy fields and the onboarding date.
      Builds before 50 belonged to the old developer account's app ID, so they can't update into
      this app.
    - Android: one. Room has been at version 1, unchanged, since before versionCode 2.
  - **The trap (proved with a macOS SwiftData probe, 21 Dec 2026).** Today `KeelSchemaV1` points
    at the live model classes, so a field added inside V1 migrates quietly. But once a second
    version with a migration stage exists, SwiftData recognises a store only by an exact match
    with a frozen version's shape. A store from a build that extended V1 in place, or one older
    than the frozen V1, fails with `unknownDataStoreSchema`, whichever shape V1 is frozen as. With
    P1a that means the recovery screen, not deletion, but she still can't open Keel. So:
    - When the first new version lands (likely P1d's device state), freeze V1 as a copy of
      today's models (builds 53 to 61), and add V0, a frozen copy of builds 50 to 52's shape, with
      a lightweight stage to V1. Stores from both then open.
    - From then on, every model change, even an added optional field, gets a new version and a
      stage.
  - **Work:**
    - Upgrade fixtures for builds 50, 51 and 52 (`make_ios.sh`). Their golden restore has to
      skip the fields those builds don't have.
    - iOS: a schema snapshot test. A committed description of each version's models (entities,
      fields, types, optionality, relationships, unique attributes), compared with the live
      models. A model change without a new version fails it, which the upgrade test alone can't
      catch, because an in-place additive change still opens.
    - iOS: the freeze above, done in the slice that adds the first new version (P1b), with its stage
      tested against every fixture.
    - Android: `room-testing` with the exported schemas as test assets, a `MIGRATIONS` list wired
      into both builders, and a test that every version has a committed schema and a migration
      step from the one before (`MigrationTestHelper.runMigrationsAndValidate`). An entity change
      at the same version already fails the upgrade test (Room's identity check).
  - **Gate:** the upgrade tests in both suites open every fixture, iOS 50 to 61 and Android 2 to
    6, through the migration path. A test-only model change with no new version fails a test on
    each platform (shown once, then reverted).

- **P1b, stable built-in symptom IDs (R2) and chip preferences (D6): done 22 Dec 2026** (outcome in §8)
  - **Gate:**
    - Fails first: two fresh stores on the same platform give a built-in symptom different IDs.
    - `fixtures/sync/builtin-symptom-ids.json` maps each catalog name to its ID. Both suites
      derive every ID and must match it exactly.
    - An upgrade fixture whose links point at the old random IDs opens with every check-in
      showing the same symptoms and severities as before, on both platforms.
    - Moved and hidden chips are where she left them after the update.
    - The cross-platform backup tests show built-in links resolving after a restore in each
      direction.
    - Simulator and emulator: update an install of the previous build that has check-ins, moved
      chips and hidden chips. Past entries, Home and the chip row look the same before and after
      (screenshots).

- **P1c, natural keys for per-day records (R4): done 22 Dec 2026** (outcome in §8)
  - **Gate:**
    - Fails first: writing the same medicine, day and slot twice, as two phones would, gives two
      rows. The same for an activity and day.
    - `fixtures/sync/natural-keys.json` maps keys to IDs, and both platforms derive identical IDs.
    - An upgrade fixture holding duplicates opens with one row per key. Which row is kept follows
      a rule written down in the slice and tested on both platforms.
    - Auto-log, Mark taken and skip-if-logged reminders behave as before: the existing reminder
      tests, plus one with a merged dose.
    - Simulator and emulator: seed duplicates through the debug harness and update. Home shows
      the dose once, and Reports and the GP summary counts match the export.

- **P1d, device state out of the profile, one profile per account (R5, R12): done 22 Dec 2026**
  (outcome in §8)
  - **Gate:**
    - An onboarded install from each fixture opens to Home, not the welcome screen, with Health
      connection and reminders as they were.
    - Profile fields come through unchanged. Restore treats device state as written down in P1h,
      or the change goes to the owner first.
    - Simulator and emulator: update an onboarded install. Home opens, and More > Profile shows
      the same details.

- **P1e, days across time zones (R6): done 22 Dec 2026** (outcome in §8)
  - **Gate:**
    - `fixtures/sync/days.json` lists instants with time zones (Sydney, Auckland, Perth, London,
      Los Angeles; a daylight saving change; just before and after midnight) and the expected
      day. Both platforms' day functions match it for every day-keyed record: medicine logs,
      activity logs, cycle entries and how check-ins group by day.
    - If the platforms disagree, the slice adds the local-day column (§4), and the fixture test
      proves the fix.
    - What happens on a time zone change (written down in P1h) is kept, or changed with the
      owner's agreement, and tested.
    - Simulator and emulator: log entries, change the device's time zone, and the entries stay
      on the days the fixture says.

- **P1g, write paths (R10): done 22 Dec 2026** (outcome in §8)
  - Fix the Activities edit, route the direct inserts through repositories, and tombstone the
    eating answer.
  - **Gate:**
    - Fails first (iOS): editing an amount on Activities leaves `updatedAt` and the sync status
      unchanged, and clearing an eating answer leaves no tombstone.
    - L2 on both platforms: for each synced model, every repository write leaves the row pending
      with a newer `updatedAt`, and every delete leaves a tombstone.
    - A static guard on both platforms fails if a synced model is inserted or deleted outside the
      persistence layer (like the theme-colour guard). It's seen to fail on a planted violation
      first.
    - Simulator: edit an amount on Activities and clear an eating answer; a DEBUG probe prints
      each row's sync status and `updatedAt`.

- **P1 exit** (ships as 1.1.0 on both platforms)
  - Every slice's gate has passed, and both suites pass.
  - The iOS Release simulator build runs each slice's checks. The Android release bundle still
    has no `INTERNET`, and the same 26 permissions as versionCode 6.
  - Real phones, updated the way she'll update:
    1. Today's App Store build on an iPhone, and versionCode 6 from Play internal testing on an
       Android phone, used with real entries for a day.
    2. Update through TestFlight and Play internal testing.
    3. Walk the manual steps for F01 to F22. The export after the update matches the one before,
       apart from the intended changes.
  - Not covered: iOS builds before 50, which belonged to the old developer account's app ID and
    can't update into this app.

**P2: backend (no app changes): DONE 31 Dec 2026 (built and passing on dev 30 Dec, bc49fc6;
Confirm email checked 31 Dec; outcome below)**
- Doesn't ship on its own (owner, 28 Dec 2026): nothing uses the server until P3c, and nobody
  but testers until P5.
- The `supabase/` project; migrations for §3's tables, the health tables included (§10); RLS,
  grants, triggers, the counts function, `app_config`, `delete-account` without the Apple
  token step (that comes in P3c).
- Auth settings: Confirm email on (D3), which is the hosted default. The owner confirmed it in the
  dashboard on 31 Dec 2026, and `supabase/README.md` records it.
- pgTAP tests (L5), and contract fixtures in `fixtures/sync/contract/` (rows in, server state
  out).
- Built directly on the Keel dev project (`fvhivsajpszuoxhatquy`). `supabase/migrations/` holds
  every change, so dev can be rebuilt from the files. Tests use test accounts only and undo their
  changes. Dev is on the Free plan and pauses when idle, so it may need waking in the dashboard.
- **Gate:**
  - Fails first: the pgTAP tests are written before the migrations and fail against the empty
    schema.
  - The pgTAP tests pass on the dev project. For every table they check:
    - she can read and write her own rows, with the statement the Data API sends, for a new
      row, a newer change and an older change;
    - another account can't read her rows, insert as her, update them or delete them;
    - she can't delete her entries, and can delete her own health rows but no one else's;
    - signed-out requests get nothing, except reading `app_config`;
    - `owner_id` can't be changed;
    - an older update is dropped, an equal one is accepted, and an `updated_at` far ahead of
      the server's clock is set to the server's time;
    - on her entries' tables, tombstones are kept and emptied of everything but the envelope,
      and undoing a delete fills the row again;
    - timestamps come back exactly as sent, to the millisecond;
    - the counts function counts only the caller's rows, live and tombstones apart;
    - deleting her auth user leaves no rows in any table.
  - A concurrency test with two connections (outside pgTAP if it has to be) shows a cursor never
    skips a row that commits late.
  - Every contract fixture produces its expected server state.
  - Calling `delete-account` as her leaves no rows in any table and no auth user, and it
    refuses a call without her session (a test that calls the function; pgTAP can't).
  - Through the Data API (curl with the publishable key and a dev test account), each table is
    reachable signed in and refuses signed out.
  - From an empty dev schema the migrations apply cleanly, and the security and performance
    advisors are clean (a warning that can't be fixed on the Free plan is written down, with
    why).
  - Both app suites are unchanged from the P1 baseline.

**P2 outcome (30 Dec 2026).**
- **What's on dev:** migration `20261230130012_sync_schema` (`supabase/migrations/`), applied
  through the Supabase connection; dev's recorded copy has the same checksum as the file. The
  `delete-account` function, deployed with `verify_jwt` on. pgTAP 1.3.3 (dev only, P0).
- **Choices made while building it** (each in the migration's comments and `supabase/README.md`):
  - Columns are the apps' field names in snake_case, so each app maps them with one rule.
  - Every column but the envelope is nullable, and nothing checks enum-like values.
  - No foreign keys between her tables: uploads come in any order, and a check-in's symptom can
    be a built-in, which has no row.
  - `app_config` starts with sync off and 1.1.0; the owner turns sync on for each project.
  - Health rows name their platform `appleHealth` or `healthConnect`.
  - Not on the server: `appleUserID` (the account knows her Apple sign-in) and the phone's own
    state (P1d). `tracking_start_date` is on her profile.
  - The write trigger is a security definer function in `private`, so the Data API's roles need
    no access to the change cursor. Nothing can call it directly.
- **Gate:**
  - **Fails first:** against dev's empty schema, 44 of the 45 tests failed. The one that passed
    checks `app_config`'s starting values only on a fresh schema, and says so. One test passed
    vacuously at first (every timestamp is `timestamptz(3)`, with no tables to check); it now
    also requires all 13 tables to have one.
  - **pgTAP: 45 tests, 496 checks, all pass,** from an empty schema with the migration applied in
    the same rolled-back transaction, and again against dev as applied. They cover every bullet
    above for all 12 tables, the 12 contract fixtures (63 cases: rows in, the row kept), the
    counts, `app_config`, deleting her auth user, grants, policies, indexes and the private schema.
  - **Two connections (`supabase/tests/node/cursor.mjs`), 7 checks pass:** a second write for the
    same account waits on its advisory lock while the first is open; a pull meanwhile sees
    neither row; the late commit's neighbour gets a later `server_seq`; the pull from the same
    cursor then gets both, in order; another account's write doesn't wait.
  - **HTTP (`supabase/tests/api.mjs`), 105 checks pass:** every table refuses signed-out reads and
    writes; `app_config` reads signed out; the private schema isn't exposed; she writes, reads
    back to the millisecond, and an older change is dropped (the Data API answers 200 and
    nothing); she can't delete her entries and can delete her health rows; the counts; 1,001
    check-ins upload in one request and a pull returns 1,000 (max rows); `delete-account`
    refuses no credentials and the publishable key alone, deletes her, leaves every table empty
    for her old session, which can't write any more, and the account can't sign in.
  - **Advisors:** security clean (the P0 warnings went with `rls_auto_enable`'s grants).
    Performance: one INFO, "unused index", for the nine pull indexes; nothing pulls until P3.
  - **Dev left clean** after every run: no test schema, accounts, sessions, rows or locks.
  - **Apps:** P2 changed neither. iOS stays at 505. Android is at 905 for a separate change the
    same day (Health Connect's import report), not P2.
- **How tests run (owner, 30 Dec 2026):** through a direct connection to dev
  (`supabase/tests/node/pgtap.mjs`), which refuses any script that doesn't roll back. The
  Supabase connection asks the owner to confirm each test run, because the tests check that some
  deletes are refused. Test accounts are made already confirmed, by SQL, and deleted after.
- **Confirm email:** on; the owner checked the dashboard on 31 Dec 2026.
- **For P3** (from the contract fixtures and the HTTP checks): an app sends whole rows, with
  timestamps in UTC to three decimals; uuid columns come back in lower case, and text that holds
  an id (a dose's `slot`) exactly as sent; a 200 with nothing means the server kept a newer row.
- **Not verified:**
  - The cursor test wasn't seen failing: running it against a trigger without the lock would
    mean changing dev's live trigger. Its first check fails without the lock by construction.
  - Prod: nothing there until P5.

**P3a: iOS sync engine (no network): built, 31 Dec 2026 (outcome below)**
- The `SyncMode` state machine.
- Engine rework: R8, R9 and R13; paged pull with per-table cursors; reminders and insights after
  a pull; count verification.
- `FakeSyncProvider`; contract tests against `fixtures/sync/`.
- Delete the CloudKit code.
- **Gate:**
  - The fake is held to the server: it passes the same contract fixtures as P2's pgTAP tests, so
    a scenario that passes on the fake means the same on the server.
  - L4: S1 to S21 pass against the fake. Each one written for a known bug fails first (S4 for
    R8; S5 after an ownership re-stamp for R9).
  - L1 runs twice: the full suite in local-only mode, and again with the fake attached.
  - S17: in local-only mode the sync provider is never built (a test asserts it). There's no
    networking code in the app yet.
  - No CloudKit symbol is left in the build, and the entitlements are unchanged (HealthKit only).
  - Simulator: a DEBUG probe attaches the fake to a real store, runs S1 and prints the counts.
    The Release build opens and runs local-only as before.

**P3a outcome (31 Dec 2026).**
- **Built:**
  - `SyncMode` (local-only, connecting, uploading, syncing, paused) in `DeviceState`, with her
    account, a cursor per table, the last sync, the Apple Health backup switch and its deletion
    queue. Schema: 1.1.0's models frozen as `KeelSchemaV2` (written from the model sources; it
    matches the recorded 2.0.0 shape exactly), and `KeelSchemaV3` adds those six fields and a
    `dayKey` on the three health models, with a lightweight stage. All 11 shipped builds' stores
    open through it.
  - The wire: `SyncTables` holds the server's columns and types, `SyncWire` sends whole rows
    (null where there's nothing, times to the millisecond with a Z) and reads what the server
    returns, and `RemoteRecord` is keyed by server column names. The mapping gained
    `is_tracked`, `auto_log_doses`, `stopped_at` and her chip choices (`symptom_choices`), all
    missing before, and dropped `appleUserID` (not on the server, P2) and insights (R13).
  - `SyncEngine`, per pass: `app_config` (kill switch or minimum version: paused, nothing sent);
    push in upload order, 200 rows a request, saved after each request; pull every table after
    its `server_seq` cursor, 1,000 rows a page; Apple Health; then, while uploading, the counts.
    - R8: a row changed while its request was on its way stays queued.
    - A row the server dropped for a newer copy brings that copy back, so the phone and the
      server agree.
    - A pass sends every table's rows from one snapshot taken before its first request, and
      pulls go children first (links before check-ins, doses before medicines): a link's
      check-in is sent no later than the link, so every pulled link brings what it points at.
    - Pulled rows apply by the server's rule: an older one is skipped, the same time takes the
      server's copy, a tombstone keeps her copy's fields on the phone (hidden) while the server's
      is empty.
    - After a pull: medicines deleted or stopped on another phone lose their reminders here (S6;
      the refresh alone only reschedules active ones), active ones reschedule (S18), insights
      refresh.
  - R9: signing in moves every row but built-ins to her account (`local-` ids and group B's old
    Apple ids alike), keeps each row's `updatedAt`, and queues every row (R14).
  - Apple Health backup: its own path (`HealthUploadable`, not `RemoteMappable`); ids from
    measure, day and platform, in `fixtures/sync/natural-keys.json`; each row's day fixed as
    text at import (rows from earlier builds get theirs at launch), and the importer matches
    days by that text, so a new time zone doesn't make a second row. Removals are queued while
    the backup is on; turning it off deletes every server copy on the next sync.
  - Restore while syncing merges, newest wins (D11): the archive is restored into a scratch
    store as a local-only restore does it, then merged with the pull's mapping.
  - Settings shows Delete all my data only in local-only mode (S21).
  - CloudKit removed: `CloudKitSyncProvider`, `CloudKitDebugProbe`, the schema-seed probe,
    `cloudkit/`, `scripts/cloudkit-schema.sh`, and `NoopSyncProvider` with its timestamp cursor.
  - `FakeSyncServer` and `FakeSyncProvider`, DEBUG only.
- **Gate:**
  - **The fake is held to the server:** `SyncContractTests` (12 tests) pass on all 63 contract
    cases, the ones P2's pgTAP tests hold the dev server to. Seen failing first on the
    same-time rule (the phone skipped a pulled row the server would take), and on a medicine
    column removed by hand.
  - **L4:** `SyncScenarioTests`, 30 tests covering S1 to S21. S4 (R8), S5 after signing in (R9)
    and the pull order were seen failing on the old behaviour first.
  - **L1 twice:** 555 tests pass in local-only mode, and 555 again with every app environment
    signed in to the fake (`KEEL_SYNC_FAKE=1`, one test skipped by design). The second run found
    a real start-up order bug: signing in wrote this phone's record before an earlier build's
    onboarding and Health connection were moved into it, so they were lost. It was in the DEBUG
    attach only, now fixed.
  - **S17:** in local-only mode the engine builds no provider (two tests, the engine and the app).
    The release build has no provider at all, no fake (`nm` finds no `FakeSync` or `DebugSync`
    symbol), no dev address, and doesn't link CloudKit.
  - The entitlements are unchanged: HealthKit only.
  - **Simulator, Debug, `-uitSyncProbe`:** the golden backup restored into the real store, all 57
    rows marked synced as shipped iPhones mark them, then one pass. It pushed 52 rows (built-in
    symptoms stay on the phone), all 9 tables' counts matched the server's, and the mode became
    syncing. Stop syncing then emptied the server and kept the phone's data.
  - **Simulator, Release:** the same store opens local-only, Home showing her medicines.
  - Android's `NaturalKeyTests` still pass with the health keys added to the shared file.
- **Choices made while building** (say if any should change):
  - The Apple Health backup switch is on this phone (`DeviceState`) for now, and turning it off
    deletes every health row on the server, from every phone: the consent is hers. Where the
    consent is recorded (her account, for §6) comes with its screen in P3c. Until then (third
    review): another phone of hers with the switch on keeps it on, still thinks its rows are on
    the server, and goes on uploading new imports. P3c's account-level consent must reach every
    phone: off everywhere, and each phone's rows queued again if she turns it back on. Also
    (fourth review): two iPhones give a day's reading the same id (measure, day, platform), and
    health rows are never pulled, so removing imports on one phone deletes the copy another
    phone thinks is backed up. P3c decides whether each phone's readings get their own key, or
    a removal asks her other phones to upload theirs again.
  - After an upload, the pull brings her own rows back and applies them (the same time takes the
    server's copy), so the first upload also reschedules reminders.
  - Apple Health counts aren't compared: the server holds every platform's rows.
  - A restore while syncing doesn't merge the archive's Apple Health rows; Apple Health brings
    them back.
- **Not done, and not verified:**
  - The restore screen still says a restore replaces everything; while syncing it merges. The
    wording comes with P3c's screens, before which nobody can be syncing.
  - Screens are P3c's: S8's onboarding skipping her profile on a new phone, and the Sign out,
    Stop syncing and Delete account flows. The engine's side of each is tested, and S13 through
    the app environment.
  - Reminders for a medicine ended elsewhere: the cancel is tested as the pull's outcome, not
    as notification delivery.
  - A pulled link to something this phone doesn't have (a built-in from a newer catalog) is
    applied without it and logged; if she then edits that link here, it goes up without it. For
    P3b and P3c to settle.
  - No real phones and no network, by design.
- **Independent review (31 Dec 2026):** a fresh reviewer found five defects, each confirmed by a
  test that failed; all five are fixed, and each has a regression test that fails on d9f913d
  (iOS 562 tests in both modes after the fixes; Android got the same fixes in P3b):
  1. A dose or activity first seen on a phone as another phone's removal arrived empty (the server
     empties a tombstone), and answering it again there kept it empty: the answer didn't show and
     the server got `activity_id ""` or `slot null`. Bringing a record back now writes its key's
     columns too.
  2. Signing out while a pass waited on the server let the pass put her records back on the
     phone. Leaving sync now stops a pass under way: it applies and saves nothing more.
  3. Apple Health deletions could be lost: turning the backup back on before a sync cleared the
     deletion; signing out dropped a queued one with no warning; and a removal noted while the
     deletions were on their way was overwritten. Now turning it on keeps the queue, queued
     deletions count as unsent for sign-out, and the pass takes off only what it sent.
  4. The engine only worked with a lower-case account id (supabase-swift gives upper case). The
     account is lower-cased at sign-in, and pulled rows take it as their owner.
  5. A check-in and its symptom saved while check-ins were being sent could send the link
     without its check-in, leaving it unlinked on her other phones for good. The pass now reads
     every table's rows before its first request.
  - **Second review (of the fixes, 2b0e2ce):** all five confirmed closed (each new test fails on
    d9f913d for the reason in its name). It found three more, each now fixed with a test that
    fails first (iOS 565 tests in both modes):
    1. Activities' amounts and eating answers and the check-in's sleep were stamped with this
       phone's id instead of her account, so while she synced they never uploaded and sign-out
       erased them unwarned (in d9f913d too). The environment now hands every write its
       sync-aware owner, and the write-path guard refuses `auth.ownerID` as a row's owner.
    2. Turning the Apple Health backup off and on during an upload marked the batch sent, then
       the kept deletion emptied the server (from fix 3). A batch is now marked sent only if the
       backup is still on with no deletion queued, and after deleting every row the phone queues
       them all again.
    3. Turning it off during an upload didn't stop the rest of the upload, and the deletion waited
       for a later pass. The upload now stops, and a deletion queued during a pass runs before it
       ends.
  - **Third review (of a9237ec):** all three fixes hold for every path, with no change for
    local-only users. It found one more, now fixed with a test that fails first: a health row
    removed and imported again (the same key, so the same id) while its deletion waited was
    uploaded, marked sent, then deleted on the server by that deletion. Rows whose ids a deletion
    sent now go up again. The two safeguards against an off-and-on switch mid-upload (no batch
    marked sent while a deletion waits; every row queued again after deleting them all) each
    covered for the other in the tests; each now has an assertion of its own, seen failing
    without it. The write-path guard's exception now excuses only the line that makes the owner.
  - **Fourth review (of 17794f8):** sound; every ordering of a removal, a re-import and the
    deletion was tried. Small follow-ups done: the requeue throws if it can't read the rows (so
    the deletion stays queued), and the guard matches the exact expression and resolves
    symlinked paths.
  - Not changed: the contract fixtures have no clock-far-ahead case (the stored time depends on
    the server's clock, so it can't be a fixed file); the fake's cap is tested against itself and
    P2's pgTAP test holds the server to it. Build 62's upgrade fixture was added afterwards
    (31 Dec 2026), with Android's versionCodes 7 and 8: every 1.1.0 store opens through the new
    schemas with nothing lost.

**P3b: Android sync engine (no network): built, 31 Dec 2026 (outcome below)**
- The `:core:sync` port of P3a, WorkManager, and `OwnershipMigration` (closing D21 of the port
  plan, with R9 fixed).
- **Gate:** as P3a, with the same scenario names and contract fixtures (a row each in
  `test-parity.md`). The WorkManager jobs are tested with WorkManager's test helpers, and the
  release bundle still has no `INTERNET`.

**P3b outcome (31 Dec 2026).**
- **Built:**
  - `:core:sync` (an Android library): the server's tables and columns (`SyncTables`), the wire
    (`SyncWire`, `SyncTime`, `JsonValue`), `RemoteRecord`, `SyncMode` and `SyncCursors` with iOS's
    raw values and JSON, the `SyncProvider` interface, and `HealthUploadQueue`. The fake server and
    provider are in its `src/debug`, so no release build has them.
  - The engine, the applier and `OwnershipMigration` are in core/data (`data/sync/`), the only
    module that writes her records (P1g), over a `SyncDao` with one checked query per table and
    job. iOS's rules throughout, and every P3a review fix from the start. Android specifics:
    - Ids are upper case on both phones; a pulled row's lower-case ids are upper-cased.
    - A pulled row is weighed and written in one transaction, so an edit she makes at the same
      moment is never overwritten by an older copy; a sent row is marked synced by an update
      that only matches the time that was sent (R8).
    - A pulled link whose check-in or symptom isn't here, and a dose whose medicine isn't, is
      applied without it, as on iOS (a link's check-in may be null since the review below).
    - `device_state` is written field by field: the engine and onboarding write it at the same
      time, and a whole-row copy from one would undo the other's change (true before P3b too,
      for onboarding and the Health Connect connection).
    - Leaving sync (sign out, stop syncing, delete account) waits for a running pass to end.
  - Room: her records' version 3 (the sync state on `device_state`, local-only for everyone who
    updates) and the health database's version 2 (`dayKey`). Health Connect rows get their
    natural-key ids and day at launch, are matched by that day, queued for upload when new or
    changed, and noted when removed while she backs them up.
  - Restore while syncing merges, newest wins (`BackupService.merge`).
  - The app: the container builds the engine (no backend in release; the fake in debug, which
    only the probe signs in to) and gives every repository the sync-aware owner. A pull cancels
    the alarms of medicines ended elsewhere, lays the others out again, and refreshes Looking
    back. `SyncWorker` (WorkManager): one request at a time once connected, after her changes
    (Room's change tracker, a 2 second pause) and when she opens Keel; an hourly job while she's
    signed in; failed or unfinished passes tried again up to 8 times. Settings shows Delete all
    my data only in local-only mode.
  - Debug probe `--ez uitSyncProbe true [--es uitSyncProbeRestore <path>]`.
- **Gate:**
  - **Contract:** core/sync `SyncContractTests` (15) on all 63 cases, and core/data
    `SyncRecordContractTests` (every entries case through a pull and back). Seen failing on a
    removed medicine column (4 failures, as on iOS).
  - **L4:** core/data `SyncScenarioTests` (41): S1 to S21 by iOS's names and every P3a review
    regression. S4 (R8), S5 after signing in (R9) and the pull order seen failing on the old
    behaviour; each review regression seen failing without its fix. App `KeelAppControllerTests`
    covers S13, S17 for the app, the Settings data option, a restore while syncing, and a medicine
    stopped elsewhere losing its armed alarms (iOS checks that as the pull's outcome).
  - **L1 twice:** every Android test passes (984 at the gate, lint clean), and the app's 120 again
    with every launch signed in to the fake (`-Pkeel.syncFake=true`; two skipped by design). Two
    tests needed telling what's expected while she syncs: new rows are her account's, and a
    restore merges (D11).
  - **WorkManager:** app `SyncWorkerTests` (4) with WorkManager's test helpers.
  - **Upgrades:** versionCodes 7 and 8's databases (1.1.0, version 2) added as fixtures; all seven
    builds' databases open through version 3 with nothing lost.
  - **Emulator (API 36), debug:** versionCode 8 installed with the golden restored, then today's
    build over it: it opened onboarded on Home with her medicines. The probe then marked all 58
    rows synced, signed in to the fake and ran one pass: 53 rows up, all 9 tables' counts
    matched, mode syncing; Stop syncing emptied the server and kept the phone's 8 check-ins.
  - **Release:** `INTERNET` absent and the permissions the same 26 as versionCode 6
    (`ACCESS_NETWORK_STATE` comes from WorkManager, already there). R8's mapping has the engine
    but no fake, debug sync, harness or dev ping, and the dev project's address isn't in the dex.
    A fresh release install on the emulator onboarded, saved a check-in that was still there after
    the app was killed, and Settings showed Delete all my data. (The release build is signed with
    the upload key, so it couldn't update the debug install; its upgrade path is the fixtures.)
- **Not done, and not verified:**
  - As P3a: the screens are P3c's, and there's no network or real phone by design.
  - Health Connect consent is this phone's, as on iOS (see P3a's choices).
  - Release builds have the sync classes but never build a provider; the first network code is P3c.
- **Independent review (31 Dec 2026):** six defects, none in the migrations, cascades or
  constraints. Each is fixed with a test that fails first (Android 984, iOS 569 in both modes):
  1. A symptom link removed on another phone arrives as an empty tombstone with no check-in, which
     Android's schema couldn't hold, so a second phone's counts never matched ("backing up" for
     good). Version 3 (unshipped, so amended) lets a link's check-in be null, and the applier stores
     such links as iOS does.
  2. A write that read the owner while she was signing in, and saved just after her rows moved,
     kept this phone's id and never uploaded. Each pass now moves any such rows first, and health
     rows move after her account is recorded.
  3. A row the server dropped for a newer copy was marked synced before the copy was fetched; a
     cut-off fetch left the phone's older copy for good. It now stays queued until the copy is
     applied (iOS had the same structure and gets the same fix).
  4. A health row restored from an older backup could go up with no day (the server refuses it) or
     under its random id. A health row now goes up only once it's on its key's id (iOS too).
  5. A paused pass (the kill switch) was retried 8 times per request. It's now left to the hourly job.
  6. Tests: the write-path guard's AppContainer exception now covers only the line that makes the
     owner, and the worker is tested through a seam that returns real pass results.

**P3c: Supabase and accounts (internal builds only)**
- iOS: supabase-swift (Keel's first third-party package, D7), only in `Sync/Supabase/`.
- Android: supabase-kt in `:core:supabase`, with `INTERNET` in internal builds only.
- Sign in with Apple's token: the server keeps it from her first sign-in, and `delete-account`
  revokes it (§6, §10). Needs the Apple keys from P0.
- Screens, worded per DESIGN_PRINCIPLES.md with copy parity across both platforms:
  - Back up and sync, with the consent and the Health switch.
  - Sign in; for email, the confirmation link, which opens the app and starts the upload.
  - Password reset links that open the app (Universal Links, App Links).
  - Sync status, stop syncing, sign out, delete account.
- Release builds don't show Back up and sync until P5. The server kill switch can turn sync off
  at any time.
- Debug routes on both platforms, for these checks and P4's script: restore a file, sign in a
  test account, sync now, export to a known path.
- **Gate:**
  - Integration tests that run only when given the dev project's address (an environment
    variable on iOS, a Gradle property on Android), so the normal suites stay offline: S1 to S21
    through the real Supabase provider against dev, with test accounts created already confirmed
    and their rows cleared before each run.
  - Simulator and emulator, against dev:
    - sign up by email, confirm, back up, and see the counts verified (the confirmation through
      an inbox the built-in sender can reach, or P0's own email sender);
    - a second simulator or emulator signs in and pulls;
    - turn on the kill switch, and sync stops with the queue kept (S11).
  - Release builds don't show Back up and sync, and the Android release bundle still has no
    `INTERNET` (only internal builds do).
  - Copy parity covers the new screens.
  - Real phones against dev (L7):
    - Sign in with Apple on the iPhone, and through the web flow on Android;
    - Google on both;
    - a reset link opening the app on both;
    - background upload, the app killed mid-upload, and airplane mode;
    - the Health switch.

**P3c progress (31 Dec 2026): the providers, held to the dev project.**
- **Built:**
  - iOS: supabase-swift 2.56.0 (Keel's first third-party package, D7; pinned, with
    `Package.resolved`; v3 is still alpha), only in `Keel/Persistence/Sync/Supabase/`
    (`SupabaseImportGuardTests` fails on an import anywhere else). `SupabaseSyncProvider` over the
    Data API, `sync_counts()` and `delete-account`, rows through `SyncWire` exactly as the fake
    sends them; `SupabaseAccountProvider` (email and password: sign in, sign up with "Confirm
    email", reset, sign out) behind a new `AccountProvider` protocol. The dev project's address is
    in a DEBUG-only file.
  - Android: `:core:supabase` with supabase-kt 3.9.0 (4.0 is alpha) and Ktor 3.6.0, the same two
    providers; `AccountProvider` is core/sync's. Its manifest brings `INTERNET`, and nothing depends
    on it yet, so no app build has it.
  - `supabase/tests/node/accounts.mjs` makes confirmed test accounts (one per test) over the
    direct connection and deletes them, and shows or sets dev's kill switch;
    `tools/sync/dev_integration.sh ios|android` runs the scenarios against dev with sync turned on
    for the run and the switch put back after (it's off on dev, as the owner left it).
- **Gate so far:**
  - S1 to S21 through the real providers against dev, by the fakes' names: iOS 25 pass (41 s),
    Android 22 pass, each test on its own fresh account. The real server keeps what the fake keeps:
    dropped rows come back by fetch, tombstones arrive empty, the 5-minute cap holds, natural keys
    make one row, `delete-account` removes the account and every row (S13, S16). S11 (the kill
    switch is the whole project's) is left to the fake, P2's pgTAP test and the simulator gate.
  - Dev is left as it was after each run: no test accounts, no rows, the kill switch off.
  - iOS Release: no dev address, no fake, debug sync or dev project; the providers are linked but
    nothing builds them. The app grew to 43 MB with the SDK.
- **Second P3b review (of 364d4de, 1 Jan 2027):** the six fixes are right; no crash, loss or loop.
  Two fixes had no test that failed without them (health rows imported during sign-in; a health
  row with its day but off its key's id), and a pass that failed while paused wasn't tried again.
  All three now have tests seen failing first, and the stale lines it found are corrected.
- **Provider review (of 662357f, 1 Jan 2027):** eleven findings, none live yet (nothing builds the
  providers in an app); all fixed, each with a test seen failing first where one can be written:
  1. Fetches and health deletions put every id in one URL; past about 200 ids every pass failed
     (removing imported health data wedged sync). They now go 100 ids a request.
  2. Android: with the SDK's lifecycle hooks the session read as gone whenever Keel was in the
     background, where the sync jobs run. The hooks are off, and the provider waits for the
     stored session to load.
  3. A lost reply to Stop syncing or Delete account stranded her (every retry failed, and Sign out
     would erase the phone believing her entries were on the server). `delete-account` now
     answers "deleted" for an account that's already gone (version 2 on dev). The first fix took a
     dead session after asking as proof of deletion; the re-review below replaced that with a
     deletion ticket.
  4. Android: signing out with no connection kept the session; signing up could return an older
     session's account. The session is cleared first, whatever the server says (iOS too).
  5. S13 and S16 now prove the server deleted the account: another session reads no rows, and the
     password no longer signs in. Asking twice is tested against dev.
  6. `dev_integration.sh` reported success when tests failed, and its clean-up could stop part way.
     It now fails with the tests, runs every clean-up step, and `accounts.mjs` writes its file
     before committing, so an interrupted run can be cleaned up.
  7. Errors: a server error, a rate limit or a timeout is "try again"; a session that can't be had
     or renewed is a new `signedOut`; a session for another account than the engine's is refused.
  8. The import guard knows every SDK module and splits on any whitespace or a semicolon.
  9. Stale comments in :core:supabase corrected.
  - Tests: against dev, iOS 27 and Android 24 scenarios pass (plus 5 Android offline provider
    tests); dev left with no test accounts, no rows, the switch off.
- **The iOS screen (1 Jan 2027, debug builds only):** Settings, Backup, Back up and sync: the
  local-only explanation; sign in or create an account (email and password; after creating one,
  "Check your email", then sign in); then the backup's state (backed up, with the last time;
  backing up; paused), Back up now, the Apple Health switch with its explanation, and Stop syncing,
  Sign out and Delete account, each confirmed in a dialog. The wording is a draft awaiting the
  owner's sign-off, the consent wording for Apple Health especially (§6).
  - Debug builds back up to the dev project; the session is kept in a file (the unsigned
    simulator build has no Keychain), the Keychain in internal and release builds (P5).
  - Debug routes: `-uitRouteBackupSync`, `-uitBackupConnecting`, and `-uitSignIn <email>
    <password>` (signs in a dev test account and runs one pass).
  - Found on the simulator: the screen never heard the mode change (a record fetched inside a
    computed property isn't observed, and a fresh install has none). The engine now keeps the
    mode, the Health switch and the last backup time as observable properties of its own; a test
    that failed first holds it.
  - Simulator, against dev: signed in to a test account, one pass pushed the 20 seeded rows with
    the counts matching, and the screen showed "Backed up" after a relaunch (the session kept).
  - Release: no dev address, no dev backend; no account provider is made, so Settings doesn't
    show Back up and sync.
- **Re-review (of 40aee1e, 1 Jan 2027):** one high finding, confirmed on both platforms through the
  real SDKs: a session that couldn't be renewed right now (offline after the token expired, a
  refresh the server was too busy to answer) read as signed out, and after an unanswered deletion
  that counted as "the account was deleted": a retry could erase her phone, or leave sync, with the
  account untouched. Fixed, each with a test seen failing first:
  1. Signed out only on a definitive answer: no session, or the server refusing the refresh (both
     SDKs then forget the session). Each request first checks her session and renews it if it has
     expired (iOS `validSession`, Android `validSession`); no connection, a server error, a rate
     limit or a token turned down after that check is offline. Tested through the real SDKs
     against a server the test answers for (iOS 15, Android 14 offline provider tests).
  2. Deletion tickets (§10 Functions): migration `20261231234720_deletion_tickets` on dev,
     `delete-account` version 3 (records the ticket; 409 `not_deleted` when deleting failed, so the
     phone says nothing was deleted) and `deletion-status` version 1. pgTAP: the apps can't reach
     either function or the table; the status follows the account; only hashes are kept; 48 pass.
     The phone keeps the ticket on its device record (`deletionTicket`, replacing
     `deletionRequestedAt`: iOS V3 and Android version 3 amended again, unshipped). A lost reply
     keeps it; a retry with no session asks `deletion-status`, and leaves sync only on "deleted".
  3. While a deletion is pending, passes wait (nothing more goes up to an account she asked to
     delete), Back up and sync says "Deleting your account", and Sign out warns that there may be
     no other copy. A pending deletion is no longer counted as an unsent change.
  4. A pass that finds her session gone shows "Sign in again" with a sign-in form for the same
     account (another account is turned away); before, the screen kept saying "Backed up" and
     Sign out claimed her entries were safe in her account.
  5. Each outcome says what happened: no answer ("doesn't know yet whether your account was
     deleted"), signed out ("Sign in again first. Nothing has been deleted."), the server saying no
     ("Nothing was deleted."). Sign-up: a weak password says so; a rate limit or server error at
     sign-in is "couldn't reach the server", not "don't match an account".
  6. Stop syncing and Delete account can't run twice at once; the Health switch has a VoiceOver
     label; Delete all my data while connecting no longer leaves the screen on the sign-in form
     (iOS; Android reads its state from the database). The debug session file is readable after
     the first unlock, so a sync started while the phone is locked works.
  - Dev installs that ran a build from 31 Dec to now have a V3 / version 3 database of an earlier
    shape: delete the app first (simulators, the emulator; nothing shipped). P4's script must start
    from a clean simulator.
  - Found while testing: supabase-kt's start-up can overwrite a session stored the moment a client
    is made (a test did; a sign-in's round trip outlasts it). Every session step now waits for
    start-up (`ready()`).
  - Tests: iOS 625 in both modes, Android 1053 (lint clean) and 125 fake-attached; against dev, iOS
    28 and Android 25 scenarios (plus its 15 offline provider tests) pass, including asking twice and
    a lost reply settled by the ticket. Dev left with no test accounts, no rows, the switch off.
- **Third review (of 91b080b, 1 Jan 2027):** deletion is safe in the direction that matters (only
  a 2xx from `delete-account` or "deleted" from `deletion-status` erases or leaves); the findings
  were ways she could be stuck. Fixed, each with a test seen failing first where one can be written:
  1. Her account deleted from another phone (or her session revoked) left this phone unable to sign
     in or prove anything, and "Nothing has been deleted" was false; her only exit, Sign out, erased
     the phone. Now, when her session is gone, Stop syncing stops on this phone and keeps
     everything (`leaveWithoutAccount`), saying it can't delete the account and that the account, if
     it's still there, keeps its copy until she signs in and deletes it. The false line is gone.
     A decision for the owner to confirm: this is a third way to leave (D5, D10, D14), offered only
     when Keel can't reach her account.
  2. `delete-account` version 4: "nothing deleted" (409) only for Auth's own refusal; after no
     answer or a server error it looks the account up (gone: deleted; there: nothing deleted;
     still unknown: 503, the phone keeps its ticket).
  3. Tickets of deleted accounts are kept (migration `20270101034132`); only failed requests'
     tickets go after 30 days. A phone back after months still hears "deleted".
  4. "Keep my account" while a deletion isn't settled: the server says whether it happened; if not,
     the ticket goes and backups start again; if so, this phone leaves sync keeping everything.
  5. A `deletion-status` failure that isn't an answer (the function missing, a garbled reply) is
     offline, never "the server said no".
  6. Android: the SDK's own background renewal is off (it forgot the session on a rate limit), and
     only Auth's own refusal (it names an error) ends a session; a gateway's page is offline, on
     iOS too. The pass's first request (the kill switch) checks her session first.
  7. Copy: "Choose a stronger password" (Auth's reasons aren't only length); "Check your connection,
     or try again in a moment" (a busy server isn't her connection); the pending state says to try
     again below, or keep the account.
  8. iOS: erasing everything stops a pass under way and drops what the engine cached
     (`forgetEverything`). Android erases inside the engine's own lock or restarts Keel.
  9. Tests: the erase-while-connecting test skips rather than passes in the fake-attached run; the
     stub answers as Auth does today (`X-Supabase-Api-Version`, the error in `code`).
  - Not changed: a deleted account's unexpired token can still send new tickets for up to an hour;
    recording them is what lets a retried request with a new ticket hear "deleted".
  - Tests: iOS 632 in both modes, Android 1064 (lint clean) and 125 fake-attached, pgTAP 48;
    against dev, iOS 28 and Android 25 scenarios (plus 18 offline provider tests), and P4's script
    passes both ways again. Dev left clean.
- **Fourth review (of 0798506, 1 Jan 2027):** no path loses data on the phone; fixed, each with a
  test seen failing first:
  1. Android still read a real gateway page (nginx, a Cloudflare challenge, an empty body) while
     renewing as Auth's refusal (the SDK names an unreadable body "Unknown error"): now only a
     snake-case Auth code ends a session.
  2. "Keep my account", and `delete-account` after no answer, could call a deletion still running
     "not deleted". The ticket now records the outcome when the function knows nothing was deleted,
     and `deletion-status` answers "pending" while the account exists, no outcome is recorded and the
     request is under ten minutes old (migration `20270101041416`, `delete-account` version 5: 409 only
     for Auth's refusal, 503 while unsure, "already gone" only on Auth's `user_not_found`). The apps
     treat "pending" as no answer: the ticket stays.
  3. Stop syncing always tries to delete the account first, and offers to stop on this phone keeping
     everything only when that finds her session gone (it no longer chooses from a cached flag, and
     the row's subtitle stays true). That offer names a Health deletion she asked for that it can't
     send, and it signs the stored session out. It waits while a deletion isn't settled.
  4. iOS runs one leaving action at a time in the engine (a second could forget a ticket the first
     still needed); Android already did, in its pass lock.
  5. Keep my account says "Sign in again" when her session is lost too; with no answer it says Keel
     hasn't heard back.
  6. Tickets of deleted accounts are kept two years, not for ever (an index on the request time).
  7. The erase test drives the app's own `eraseAllData` (it passed with the old `refresh()`).
- **The P4 script's review (of 10801aa and 1fc5288, 1 Jan 2027):** the comparison could pass what it
  shouldn't. Fixed: a failed iOS build stops the run (it ran the last build); each pass must report
  no failure, and the phone that backs up its counts verified; extra doses only as one automatic
  dose per medicine, day and time of day, today or yesterday; a bool never equals a number; ids
  compare exactly; on the phone that pulled, health samples and `appleUserID` must be absent, not
  skipped; an extra built-in only if it's the catalog's id for its name; `--tamper` changes a chosen
  live check-in; the first phone syncs again and the two phones must agree exactly (`--agree`); the
  emulator's zone goes back even if it had none (GMT); Android debug routes don't run again when
  the activity is recreated, and a missing restore file is logged, not a crash; iOS `-uitRestore`
  refuses on a signed-in phone (the screen merges there). `test_compare.py` has 18 tests.
  - Tests: iOS 635 in both modes, Android 1068 (lint clean) and 125 fake-attached, pgTAP 48; against
    dev, iOS 28 and Android 25 scenarios, and the P4 script both ways with the two phones agreeing;
    `--tamper` caught twice. Dev left clean.
- **Fifth review (of 99c9bf0, 1 Jan 2027):** no data loss; fixed, each with a test seen failing first
  where one can be written:
  1. The first phone's last export was only compared with the other phone (`--agree`, which can't
     see what never travels). Now every export is held to the golden too. That check found the
     restoring phone's imported health samples take new ids at the next launch (the designed rekey
     to their natural keys, P3b; every reading unchanged), so health samples are matched by their
     natural key, which must be unique.
  2. iOS "Stop syncing on this phone?" was a second alert raised while the first closed, which
     SwiftUI can drop: it's now a card on the screen, on both platforms.
  3. iOS read a gateway's JSON with no Auth code while renewing as a refusal (Android no longer did):
     now offline.
  4. "Pending" has its own answer and wording: "Keel hasn't heard yet whether your account was
     deleted. Try again in a few minutes.", not "couldn't reach the server".
  5. `delete-account` version 6: Auth's own error (a refusal or a database error it rolled back)
     means nothing was deleted; only no answer from Auth is "unsure". A failed outcome record is
     logged.
  6. Tests: a second leaving action while one waits on the server is refused (iOS); pgTAP for a
     retried ticket (it starts again) and another account sending it (no change).
  7. The check's dose allowance: only at one of the medicine's dose times, and today (or tomorrow
     across midnight); an extra built-in only if untouched; `--agree` lets a built-in differ only if
     untouched.
  8. Debug routes: "sync now" waits for the app's own pass; Android's harness takes and clears its
     actions before running them; a second tap while leaving (after coming back to the screen) no
     longer says "Nothing was deleted".
  - Tests: iOS 637 in both modes, Android 1069 (lint clean) and 125 fake-attached, pgTAP 49,
    test_compare 21; against dev, iOS 28 and Android 25 scenarios, and the P4 script both ways with
    all eight comparisons at 0 differences. Dev left clean.
- **Sixth review (of af54d35, 1 Jan 2027):** no data loss; fixed, each with a test seen failing first
  where one can be written:
  1. Android queued a second leaving action (from a screen she came back to) behind the first, so it
     ran against what the first left and said something untrue ("Your account is kept" after the
     deletion; "Nothing was deleted"). It's refused now, as on iOS, and both say "Keel is still
     working on that."; Keep my account with nothing pending makes no claim.
  2. The "Stop syncing on this phone?" card could come back later in the same visit: it goes once her
     session is back, or when any leaving action starts, and survives a rotation on Android. It sits
     after the Health group on both platforms.
  3. The pending status line no longer says "when you're connected" (the server answered): "Keel
     hasn't heard yet whether your account was deleted. Try again below, or keep your account."
  4. The check: an extra built-in counts as untouched only if it's also in its catalog group (read
     from the iOS catalog); a health sample's id must be the golden's or a name-based one.
  5. Debug: Android's launch actions run in the app's scope (a recreated activity no longer cuts them
     off); "sync now" retries until a pass runs.
  6. Found by the review outside sync, fixed on both platforms: auto-log ticked again a dose she had
     unticked, each time she came back to Keel (its removed record was brought back). It now leaves
     a dose unticked when today's record was removed; she can still tick it herself. (The seventh
     review completed this across phones.)
  - Tests: iOS 639 in both modes, Android 1075 (lint clean) and 126 fake-attached, test_compare 24;
    against dev, iOS 28 and Android 25 scenarios, and the P4 script both ways (eight comparisons, 0
    differences). Dev left clean.
- **Seventh review (of cedce74, 1 Jan 2027):** no data loss; fixed, each with a test seen failing first:
  1. Last round's auto-log fix missed the other phone: a phone that auto-logged before pulling her
     untick stamped its row later and won, so the dose came back ticked on both. An auto-logged dose
     is now stamped with when it came due (both its times), so her untick, always after that, wins
     everywhere (a two-phone scenario on both platforms).
  2. A tombstone only counts if she unticked after the dose's current due time: a dose moved later the
     same day (or a time zone west) logs when due again, as its reminder promises.
  3. "Keel is still working on that." came from a stored message and could outlast the action. The
     engine's leaving state is now observed (iOS `isLeaving`, Android in its state), the line is
     derived from it, and the account rows are off while it's true. "Already leaving" and "nothing
     pending" are their own error types, not matched strings.
  4. Android's card survives a rotation (the state is empty for a moment after).
  - Tests: iOS 642 in both modes, Android 1079 (lint clean) and 126 fake-attached; against dev, iOS
    28 and Android 25 scenarios, and the P4 script both ways (0 differences). Dev left clean.
- **Eighth review (of 4dedaf9, 1 Jan 2027):** the due-time stamp is sound; the tombstone rule wasn't.
  Fixed, each with a test seen failing first:
  1. "Due" is reckoned where the phone is now, so flying west the same day made an untick she made
     after the dose came due look like one before it, and the dose came back ticked on every phone.
     Now an untick holds unless she then moved the dose later (the medicine edited since, and the dose
     now due after her untick), which is the case the reminder's wording promises.
  2. Android reckoned a dose at a time the clocks skip (02:30 as they go forward) as due an hour late;
     it's the moment they jump now, as iOS reckons it.
  3. iOS set the stamp only when it lowered the time, so it read the wall clock; it's set directly.
  4. "Keel is still working on that." shows only for an action started before she came back to the
     screen, and a retry clears the last message. The engines' leaving state is tested while an
     action waits on the server and after it throws.
  - Tests: iOS 643 in both modes, Android 1081 (lint clean) and 126 fake-attached; against dev, iOS
    28 and Android 25 scenarios, and the P4 script both ways (0 differences). Dev left clean.
- **Ninth review (of 1410d65, 1 Jan 2027):** reviving an untick on any rule kept undoing it (an edit
  to the medicine after the untick plus a flight west brought the dose back on every phone). Settled
  the simple way, the reviewer's option: **any untick today holds**, whatever follows; nothing false
  is ever recorded. The due-time stamp stays (it's what lets her untick win on every phone). Her
  untick is reflected in the reminder: today's reminder for a dose she unticked is the plain one,
  never "Keel will record it as taken" (both planners get today's unticked doses). Also: the "still
  working" line's rule is a tested pure function on iOS, and tested with her own action under way on
  Android; iOS and Android have tests for a dose in the hour the clocks skip or repeat. Each fix has
  a test seen failing first.
  - Tests: iOS 646 in both modes, Android 1084 (lint clean) and 126 fake-attached; against dev, iOS
    28 and Android 25 scenarios, and the P4 script both ways (0 differences). Dev left clean.
- **Tenth review (of c2dc743, 1 Jan 2027):** no defect in behaviour on either platform. Tidied: tests
  that the reminder planner is given today's unticked doses (iOS: the snapshot is now the testable
  `AppEnvironment.reminderPlans`), both seen failing without the wiring; iOS reckons "today" once for a
  re-plan (one crossing midnight no longer mixes two days); an Android comment back in place.
  Accepted: today's plain reminder for a dose she unticked on an auto-logged medicine still offers
  "Always mark taken" (it only re-saves what's already set and ticks the dose, which is what tapping
  it means). Noted: her untick wins on every phone as long as the phones' clocks are right; a phone
  whose clock runs behind could still lose to the other's due-time stamp.
  - Tests: iOS 647 in both modes, Android 1085 (lint clean) and 126 fake-attached (no sync code changed).
- **Eleventh review (of 3b181c1, 1 Jan 2027):** no defect. The iOS wiring test covered the snapshot,
  not its hand-off to the scheduler: the two new `rescheduleMedication` arguments no longer have
  defaults, so a caller can't drop them. A doc line and an import order tidied. The review loop on
  P3c and P4's check ends here: rounds ten and eleven found nothing that behaves wrongly.
- **The Android screen (1 Jan 2027, debug builds only):** the same screen and wording as iOS, with
  "Health Connect" for "Apple Health" (two new substitutions, awaiting sign-off), and a password
  field that shows and hides (`KeelTextField(isSecure)`). Debug builds depend on `:core:supabase` and
  back up to the dev project (so they carry INTERNET, as they already did for the dev ping); the
  release build has neither (checked in the merged manifests). The debug probe's account goes to
  the fake, every other account to dev. Debug routes: `--es uitRoute backup_sync`,
  `--ez uitBackupConnecting true`, `--es uitSignInEmail … --es uitSignInPassword …`.
  - Emulator, against dev (before the re-review fixes): signed in through the form, one pass sent
    8 check-ins, 3 links and 7 activities (phone and server counts matched); Sign out erased the
    phone and left the rows in the account; signing in again pulled all 18 back; Stop syncing
    deleted the account and its rows and kept all 18 on the phone. The re-review's new states
    (pending deletion, sign in again) are tested in Compose and iOS unit tests, not yet on screen.
  - The session is kept in the SDK's settings file, private to Keel: fine for dev on an emulator;
    internal and release builds need it kept with the Keystore (P5).
- **P4's debug routes and the simulator gate (1 Jan 2027):** both platforms now take, in this order,
  restore a file, sign in a dev test account (and run a pass), sync now, and export to a path (iOS
  `-uitRestore <path>`, `-uitSignIn <email> <password>`, `-uitSyncNow`, `-uitExportTo <path>`;
  Android `--es uitRestore`, `uitSignInEmail`/`uitSignInPassword`, `--ez uitSyncNow true`,
  `--es uitExportTo`), each logging a `KEEL_` line. Against dev, with one test account:
  - the simulator seeded a week, signed in and backed up 18 rows, the counts verified;
  - dev's `sync_enabled` turned off (S11, the kill switch on): the next pass paused, sent nothing,
    and the screen said "Backup is paused"; turned back on, the 4 rows queued meanwhile went up,
    verified;
  - the emulator, fresh, signed in to the same account and pulled all 22 rows; the two phones'
    exports have the same counts in every table and the same check-in ids (a first look at P4's
    comparison, which also compares every field).
  - Dev left with no test accounts, no rows, the switch off.
- **Still to come in P3c:** email sign-up with its confirmation link on a simulator (it needs an
  inbox the built-in sender reaches, or P0's own sender: an owner item), and the internal build
  that carries the screens. Owner items: Sign in with Apple and Google need their keys
  (P0), the email confirmation and reset links need Universal Links and App Links on a domain the
  owner controls (and an inbox the built-in sender reaches, or P0's own sender), the new screens'
  wording needs the owner's sign-off, and L7 is real phones.

**P4: existing-customer migration, across platforms**
- `tools/sync-e2e/`: one script that clears the test accounts' rows on dev, restores the golden on the
  iOS simulator, then syncs. It signs in on a fresh Android emulator, pulls, and exports from
  both. Then it strips device fields, sorts by id, and compares with the golden. Then the same
  the other way round.
- **Gate:**
  - The script passes in both directions (L6), and fails when one record is changed by hand
    (shown once).
  - The upgrade, on real phones with real entries:
    1. Install the shipped build and use it.
    2. Update and stay local-only for a week of real use; the export still matches.
    3. Opt in. The server's counts match the phone's, and the exports match.
  - A second phone of the same platform, and an iPhone with an Android phone: the merge loses
    nothing and doubles no per-day record (S20, S7).
  - Every run: counts verified, nothing lost.

**P4 progress (1 Jan 2027): the script, passing both ways against dev.**
- `tools/sync-e2e/run.sh <simulator>` (with `compare.py` and its 9 tests, `test_compare.py`): the
  simulator restores the golden, signs in to a fresh test account and backs up; a fresh emulator
  signs in and pulls; the first phone syncs again; all export; then the same the other way round
  on a second account. Both phones run on Sydney time, the golden's (the emulator's zone is put back
  after). Each pass must report no failure, and the phone that backs up its counts verified. Each
  export is compared with the golden by the suites' rules (see the script review below for the
  details), and the two phones' last exports with each other. Crossing the server may change only
  what it changes by design: owner and sync status; a removed record's content on the phone that
  pulled (the server empties tombstones); the Looking back cards (made at every launch); today's
  dose of an automatically logged medicine (one per medicine, day and time of day). On the phone
  that pulled, imported health samples (only ever sent, never pulled) and `appleUserID` (not on the
  server) must be absent.
- First run, on Brisbane time: 17 and 43 differences, every one of them by design or the time zone:
  per-day `date`s and two imported health samples' `day`s are where the day starts on the phone,
  which differ between Sydney and Brisbane. No record was lost, doubled or changed. Noted for the
  owner, not changed (restore semantics): an imported health sample restored in another time zone
  lands on the day its moment falls on there.
- On Sydney time: PASS both ways. 53 rows backed up with the counts verified, all 53 pulled on the
  other platform, and 0 differences from the golden on all four phones. The iPhone pulled the
  Android phone's automatic dose for today rather than logging a second (S20).
- `--tamper` (shown once): one note changed in the last export by hand; the comparison names it
  and the run fails.
- Still to come: the real phones (the upgrade with a week of real use, a second phone of each
  platform, an iPhone with an Android phone), which are the owner's (L7).

**P5: compliance and rollout**
- **Wording and store listings:** privacy policy; Your privacy on both platforms, describing
  both modes; App Store privacy label; Play Data safety; Health Connect declaration.
- **Account deletion:** in the app, plus the deletion web page Play requires.
- **Android permission:** `INTERNET` in the release build.
- **Prod:** a new project in TRY Keel Pty Ltd, in Sydney, on a paid plan with point-in-time
  recovery, and monitoring. Keep Claude's Supabase connection limited to the dev project
  (Supabase advises against connecting it to production). So the owner applies `supabase/migrations/` to
  prod (for example with the Supabase CLI against the hosted project), from the same files dev
  was built from.
- **Staged switch-on, watching counts and errors person by person:**
  1. Internal testers.
  2. TestFlight and Play internal testing.
  3. The roughly 30 live users.
- **Gate:**
  - The Android release bundle gains `INTERNET` and nothing else, compared with versionCode 6's
    26 permissions. Release builds point at prod, and the dev project's address isn't in either
    binary.
  - Prod runs the same migrations as dev (the migration lists match) with advisors clean in the
    dashboard. A smoke test on a real phone with a test account: sign up, back up, counts
    verified, delete the account, nothing left.
  - The kill switch on prod: a real phone stops syncing, keeps its queue, and catches up when
    it's turned off again.
  - The deletion web page deletes a test account completely.
  - At each stage, every person's backup reports matching counts before the next stage starts.
    Any mismatch or error stops the rollout. Only counts and errors are watched, never her
    entries.
  - Owner and legal sign-off.
