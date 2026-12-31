package com.therecalibrationyears.keel.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.TypeConverters
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase

/**
 * Her records (port of the iOS main SwiftData store). Every schema change is a version with a
 * step in [MIGRATIONS], never a destructive reset (plan D6, P1f).
 */
@Database(
    entities = [
        UserProfileEntity::class, CheckInEntity::class, SymptomEntity::class, CheckInSymptomEntity::class,
        MedicationEntity::class, MedicationLogEntity::class, ActivityLogEntity::class, CycleEntryEntity::class,
        InsightEntity::class, SymptomChoiceEntity::class, DeviceStateEntity::class,
    ],
    version = 3,
    exportSchema = true,
)
@TypeConverters(Converters::class)
abstract class MainDatabase : RoomDatabase() {
    abstract fun userProfiles(): UserProfileDao
    abstract fun checkIns(): CheckInDao
    abstract fun symptoms(): SymptomDao
    abstract fun medications(): MedicationDao
    abstract fun activityLogs(): ActivityLogDao
    abstract fun cycle(): CycleDao
    abstract fun insights(): InsightDao
    abstract fun backup(): BackupDao
    abstract fun legacyImports(): LegacyImportDao
    abstract fun deviceState(): DeviceStateDao
    abstract fun entryDays(): EntryDaysDao
    abstract fun sync(): SyncDao

    companion object {
        const val FILE_NAME = "keel-main.db"

        /**
         * Version 2 (1.1.0), with each table as Room's `schemas/.../2.json` defines it:
         * - Her chip choices get their own table (plan P1b, D6). Its rows come from the symptoms' own
         *   rows at the next launch (`SymptomRepository.syncBuiltIns`), so the step only makes it.
         * - This phone's onboarding date and Health Connect connection move off her profile into
         *   `device_state` (plan R5, P1d): connected if a live profile says so, onboarded at the
         *   earliest date one holds, as restore used to decide. The profile loses them and the phone
         *   details it stored (SQLite can't drop a column on every Android version Keel runs on, so
         *   the table is copied).
         * - Each dose, activity and period day gets its `day` (plan P1e, R6), empty until the launch
         *   step ([EntryDaysDao]) gives it the day it was logged for, from its date.
         */
        private val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `symptom_choice` (`id` TEXT NOT NULL, `categoryRaw` TEXT, `isHidden` INTEGER NOT NULL, " + // not-copy: SQL
                        "`ownerID` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, `deletedAt` INTEGER, " + // not-copy: SQL
                        "`syncStatusRaw` TEXT NOT NULL, PRIMARY KEY(`id`))", // not-copy: SQL
                )
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `device_state` (`id` INTEGER NOT NULL, `onboardingCompletedAt` INTEGER, " + // not-copy: SQL
                        "`healthConnected` INTEGER NOT NULL, PRIMARY KEY(`id`))", // not-copy: SQL
                )
                db.execSQL(
                    "INSERT INTO `device_state` (`id`, `onboardingCompletedAt`, `healthConnected`) " + // not-copy: SQL
                        "SELECT ${DeviceStateEntity.ID}, MIN(`onboardingCompletedAt`), COALESCE(MAX(`healthConnected`), 0) " + // not-copy: SQL
                        "FROM `user_profile` WHERE `deletedAt` IS NULL", // not-copy: SQL
                )
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `user_profile_v2` (`id` TEXT NOT NULL, `firstName` TEXT NOT NULL, `lastName` TEXT, " + // not-copy: SQL
                        "`birthYear` INTEGER, `mobile` TEXT, `email` TEXT, `periodsNotApplicableReason` TEXT, `hysterectomyRaw` TEXT, " + // not-copy: SQL
                        "`hysterectomyYear` INTEGER, `appleUserID` TEXT, `pathwayRaw` TEXT, `trackingStartDate` INTEGER NOT NULL, " + // not-copy: SQL
                        "`region` TEXT, `ownerID` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, `updatedAt` INTEGER NOT NULL, " + // not-copy: SQL
                        "`deletedAt` INTEGER, `syncStatusRaw` TEXT NOT NULL, PRIMARY KEY(`id`))", // not-copy: SQL
                )
                val kept = "`id`, `firstName`, `lastName`, `birthYear`, `mobile`, `email`, `periodsNotApplicableReason`, " + // not-copy: SQL
                    "`hysterectomyRaw`, `hysterectomyYear`, `appleUserID`, `pathwayRaw`, `trackingStartDate`, `region`, " + // not-copy: SQL
                    "`ownerID`, `createdAt`, `updatedAt`, `deletedAt`, `syncStatusRaw`" // not-copy: SQL
                db.execSQL("INSERT INTO `user_profile_v2` ($kept) SELECT $kept FROM `user_profile`") // not-copy: SQL
                db.execSQL("DROP TABLE `user_profile`") // not-copy: SQL
                db.execSQL("ALTER TABLE `user_profile_v2` RENAME TO `user_profile`") // not-copy: SQL
                // Each dose, activity and period day keeps its day (P1e); the launch step fills it in.
                for (table in listOf("medication_log", "activity_log", "cycle_entry")) { // not-copy: SQL
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `day` TEXT NOT NULL DEFAULT ''") // not-copy: SQL
                }
            }
        }

        /**
         * Version 3 (P3b): where this phone is with sync, on `device_state` (plan §10): local-only
         * until she chooses to back up and sync, so every phone that upgrades stays as it was. And a
         * symptom link may have no check-in (a removed link pulled from another phone, whose server
         * copy is empty), so its column takes null: the table is copied, as SQLite can't change a
         * column's NOT NULL, with every row, foreign key and index as they were.
         */
        private val MIGRATION_2_3 = object : Migration(2, 3) {
            override fun migrate(db: SupportSQLiteDatabase) {
                db.execSQL(
                    "CREATE TABLE IF NOT EXISTS `check_in_symptom_v3` (`id` TEXT NOT NULL, `checkInID` TEXT, `symptomID` TEXT, " + // not-copy: SQL
                        "`severity` INTEGER NOT NULL, `sourceRaw` TEXT NOT NULL, `ownerID` TEXT NOT NULL, `createdAt` INTEGER NOT NULL, " + // not-copy: SQL
                        "`updatedAt` INTEGER NOT NULL, `deletedAt` INTEGER, `syncStatusRaw` TEXT NOT NULL, PRIMARY KEY(`id`), " + // not-copy: SQL
                        "FOREIGN KEY(`checkInID`) REFERENCES `check_in`(`id`) ON UPDATE NO ACTION ON DELETE CASCADE , " + // not-copy: SQL
                        "FOREIGN KEY(`symptomID`) REFERENCES `symptom`(`id`) ON UPDATE NO ACTION ON DELETE SET NULL )", // not-copy: SQL
                )
                val columns = "`id`, `checkInID`, `symptomID`, `severity`, `sourceRaw`, `ownerID`, `createdAt`, `updatedAt`, `deletedAt`, `syncStatusRaw`" // not-copy: SQL
                db.execSQL("INSERT INTO `check_in_symptom_v3` ($columns) SELECT $columns FROM `check_in_symptom`") // not-copy: SQL
                db.execSQL("DROP TABLE `check_in_symptom`") // not-copy: SQL
                db.execSQL("ALTER TABLE `check_in_symptom_v3` RENAME TO `check_in_symptom`") // not-copy: SQL
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_check_in_symptom_checkInID` ON `check_in_symptom` (`checkInID`)") // not-copy: SQL
                db.execSQL("CREATE INDEX IF NOT EXISTS `index_check_in_symptom_symptomID` ON `check_in_symptom` (`symptomID`)") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `syncModeRaw` TEXT NOT NULL DEFAULT 'localOnly'") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `accountID` TEXT") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `syncCursorsJSON` TEXT") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `lastSyncedAt` INTEGER") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `healthUploadOn` INTEGER NOT NULL DEFAULT 0") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `healthDeletionsJSON` TEXT") // not-copy: SQL
                db.execSQL("ALTER TABLE `device_state` ADD COLUMN `deletionRequestedAt` INTEGER") // not-copy: SQL
            }
        }

        /**
         * One step from each version to the next, oldest first (plan P1f). Version 1 is what
         * every build up to versionCode 6 wrote, version 2 versionCodes 7 and 8 (1.1.0); a schema
         * change bumps the version and adds its step here, never a destructive reset.
         * `SchemaVersionTests` checks every step is here.
         */
        val MIGRATIONS: Array<Migration> = arrayOf(MIGRATION_1_2, MIGRATION_2_3)

        /**
         * Her records at [name] (a file name in the app's databases folder, or a full path in
         * tests). It isn't opened until first used; `StoreOpener` opens it at launch. A file
         * SQLite reports as corrupt is kept as it is ([KeepCorruptFilesOpenHelperFactory]):
         * Android's default would delete it and Room would start again empty.
         */
        fun open(context: Context, name: String = FILE_NAME): MainDatabase =
            Room.databaseBuilder(context, MainDatabase::class.java, name)
                .openHelperFactory(KeepCorruptFilesOpenHelperFactory())
                .addMigrations(*MIGRATIONS)
                .build()

        fun inMemory(context: Context): MainDatabase =
            Room.inMemoryDatabaseBuilder(context, MainDatabase::class.java).build()
    }
}
