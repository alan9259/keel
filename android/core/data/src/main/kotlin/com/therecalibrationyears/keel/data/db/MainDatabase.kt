package com.therecalibrationyears.keel.data.db

import android.content.Context
import androidx.room.Database
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.TypeConverters
import androidx.room.migration.Migration

/**
 * Her records (port of the iOS main SwiftData store). Tables are added as each milestone
 * ports its models. Version 1 stays editable until the first Play upload; from then on
 * every schema change is a migration and never a destructive reset (plan D6).
 */
@Database(
    entities = [
        UserProfileEntity::class, CheckInEntity::class, SymptomEntity::class, CheckInSymptomEntity::class,
        MedicationEntity::class, MedicationLogEntity::class, ActivityLogEntity::class, CycleEntryEntity::class,
        InsightEntity::class,
    ],
    version = 1,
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

    companion object {
        const val FILE_NAME = "keel-main.db"

        /**
         * One step from each version to the next, oldest first (plan P1f). Version 1 is what
         * every shipped build so far wrote; a schema change bumps the version and adds its step
         * here, never a destructive reset. `SchemaVersionTests` checks every step is here.
         */
        val MIGRATIONS: Array<Migration> = emptyArray()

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
