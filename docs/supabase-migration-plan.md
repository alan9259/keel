# Keel on Supabase: migration plan (scope)

> Started 21 Nov 2026. **Status (2 Dec 2026): scope agreed; every decision in §9 is answered.
> P1 (the migration-ready release, §8) has started with slice P1a (R1, the store deletion).**
> This file is the source of truth for the backend work. The detailed plan for P2 onwards
> (schema, API, screens, tests per milestone) gets added here in the same style as
> `docs/android-port-plan.md`.
>
> Every claim about the current code below was read from the repo on 21 Nov 2026 (branch
> `healthkit-isolation`, iOS build 59, Android versionCode 3). Supabase product details
> (regions, plans, SDK features) are from general knowledge and **must be re-checked against
> Supabase's docs** before the backend milestone starts.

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
1. One Supabase project (plus dev and staging) shared by the iOS and Android apps.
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
| `UserProfile` / `user_profile` → `profiles` | Yes, split | One row per account: name, birth year, mobile, contact email, pathway, region, hysterectomy, periods-not-applicable. **Device fields move out** (`healthKitAuthorized`, `onboardingCompletedAt`, `appVersion`, `deviceModel`, `osVersion`): onboarding and health connection are per device. |
| `CheckIn` / `check_in` → `check_ins` | Yes | Many per day is normal; no natural key. |
| `Symptom`, custom only / `symptom` → `symptoms` | Yes | Her own symptoms. |
| `Symptom`, built-in | No rows | Built-ins come from `SymptomCatalog` on each device. Needs stable IDs first (§4, R2). Her per-chip choices (moved, hidden) sync as a small preferences row (owner, D6). |
| `CheckInSymptom` / `check_in_symptom` → `check_in_symptoms` | Yes | After the built-in ID fix. |
| `CycleEntry` / `cycle_entry` → `cycle_entries` | Yes | Her logged periods only (imported flow lives in the health store). |
| `Medication` / `medication` → `medications` | Yes | Each device schedules its own reminders from these rows after a pull. |
| `MedicationLog` / `medication_log` → `medication_logs` | Yes | Natural key (medicine, day, slot). Needs dedupe (§4, R4). |
| `ActivityLog`, manual / `activity_log` → `activity_logs` | Yes | Includes eating yes/no and manual sleep. Natural key (activity, day). |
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
| R6 | Day-keyed records rely on each device's calendar. Across devices in different time zones, "which day" can disagree. | All day-keyed models | Prove with shared fixtures that both platforms store and read days the same way; add an explicit local-day column server-side if they don't. |
| R7 | Android has no sync engine and no ownership re-stamp (D21). | `android/core/data` | Port `SyncEngine`, `RemoteMapping`, `OwnershipMigration` and their tests. |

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

**The flow** (after the migration-ready release has run on the device)

1. She chooses "Back up and sync" (More, plus a gentle invitation card she can tap or dismiss;
   wording per DESIGN_PRINCIPLES.md). **No interruption (D1):** never a modal, never on launch,
   never mid check-in; nothing she is doing waits on it. One screen says plainly what will be
   stored, where, and that she can delete it any time. This screen is the consent moment for
   sensitive information, with the Apple Health / Health Connect upload as its own choice (§6).
2. She creates an account or signs in: Sign in with Apple, Google, or email and password (D3).
   With email, she can use sync straight away; a gentle, dismissible note asks her to confirm
   her address, and sign-out waits until it's confirmed so she can always recover her password.
   The server says whether this account already has data.
3. Locally, every owned row is re-stamped from `local-…` to her account id
   (`OwnershipMigration.reassign`, already built and tested on iOS) and queued for upload.
4. Upload in dependency order (profile, symptoms, medicines, check-ins, check-in symptoms,
   cycle, medicine logs, activity logs), in batches, as upserts keyed by the row's own UUID.
   A checkpoint after each batch means a killed app or lost signal resumes, never duplicates.
5. If the account already had data (second phone, reinstall, iPhone to Android): merge, not
   replace. Same UUID: newer `updatedAt` wins, tombstones included. Different UUIDs: both kept,
   except natural-key rows, which merge (R4).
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
  queueing, upload later. Nothing local is touched.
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
  App Links on Android) or a small hosted page. New accounts confirm their email later, not
  first (owner, D3), so nothing interrupts her; sign-out waits for a confirmed address (§5).
- **Google Play:** add `INTERNET`, redo the Data safety form, and provide a **web page** for
  account deletion requests (Play requires one for apps with accounts).
- **Encryption:** in transit (TLS) and Supabase's encryption at rest as the baseline. End-to-end
  encryption is a separate decision (D4): stronger privacy, but a lost phone without the key
  means lost data, which defeats the backup goal.
- **Security:** row-level security on every table (`owner_id = auth.uid()`), only the public
  anon key in the apps, the service key only in Edge Functions, and policy tests that prove one
  account can't read another's rows.

---

## 7. Backend scope (summary; detail comes with the plan)

- **Projects:** dev, staging, prod. Paid plan for prod (free projects pause and have no
  point-in-time recovery), with point-in-time recovery on.
- **Schema:** one table per synced record (§3), each with `id uuid` (client-generated),
  `owner_id`, `created_at`, `updated_at` (client, for last-write-wins), `deleted_at`, and a
  server-set change cursor (R3). SQL migrations in `supabase/migrations/`, run with the
  Supabase CLI; local Supabase for integration and policy tests.
- **Write path:** one upsert function per table (or one batched RPC) that enforces
  last-write-wins on the server, so two clients can't disagree on the rule.
- **Edge Functions:** delete account (all rows, auth user, Apple token revoke); per-table count
  for migration verification; minimum supported app version and the kill switch.
- **Housekeeping:** purge tombstones after a retention period (number set with legal), audit of
  deletes, monitoring and alerts on error rates.

**Client scope (both platforms)**
- iOS: `SupabaseSyncProvider` behind `SyncProvider`; auth service replacing the local-only
  `AuthService` path; account screens; sync status in Settings. This adds Keel's **first
  third-party Swift package** (D7).
- Android: port the sync seam (R7), a Supabase client (D7), `INTERNET`, WorkManager for
  background retry, the same account screens.
- After every pull: reschedule medicine reminders and refresh anything derived (insights).

---

## 8. Phases (outline only, detail after sign-off)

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
no-network release, so they move to P3.

| Slice | Covers | Platforms |
|---|---|---|
| P1a | R1: never delete a store that fails to open. A broken health store is rebuilt from Apple Health; a main store that won't open is left untouched and she sees an honest screen with Try again, help, and a "start fresh" that keeps the old data aside | iOS (Android already keeps data; its crash on a failed open becomes the same screen) |
| P1b | R2: stable built-in symptom IDs + remap of existing links; D6 chip preferences as their own record | iOS + Android, shared fixture |
| P1c | R4: natural-key IDs for per-day records + merge of any duplicates already on the phone | iOS + Android, shared fixture |
| P1d | R5: device state split out of the profile | iOS + Android |
| P1e | R6: day semantics proven with shared fixtures across time zones | iOS + Android |
| P1f | Real schema versions and migration stages from here on (every P1 schema change gets one), and upgrade tests that open stores from earlier builds | iOS + Android |

**P1a outcome, iOS (2 Dec 2026, not yet committed or shipped).** Reproduced first on the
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
  unit tested); the unlock retry (simulator has no data protection). Android side of P1a not
  started.

---

## 9. Decisions for the owner

All answered by the owner on 2 Dec 2026.

| # | Decision | Answer |
|---|---|---|
| D1 | Is an account required, or is sync opt-in with local-only kept? | **Opt-in**, and the process must be smooth with no interruption (§5). |
| D2 | Do Apple Health / Health Connect imports sync? | **Yes**, behind its own consent, for **insights shown back to her only** (never studied across users). |
| D3 | Sign-in methods | **Sign in with Apple, Google, and email and password with password recovery.** No email one-time code. Email is confirmed later, not before first use; sign-out waits for a confirmed address. |
| D4 | End-to-end encryption? | **Not in this migration.** Sydney region, TLS, encryption at rest, RLS. |
| D5 | On sign-out, does the phone keep her data? | **Remove it from the phone**, with a clear warning first. |
| D6 | Her built-in symptom choices (moved, hidden chips): sync or per device? | **Sync**, as a small preferences row. |
| D7 | Official Supabase SDKs or a hand-written client? | **Official SDKs** (supabase-swift, supabase-kt). |
| D8 | Which customers exist today? | **1.0 is live on the App Store, roughly 30 users.** |
| D9 | Ship P1 (migration-ready, no networking) first? | **Yes, first.** Started 2 Dec 2026 (§8). |
