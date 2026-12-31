package com.therecalibrationyears.keel.data.db

import android.content.Context
import androidx.room.ColumnInfo
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.Insert
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.Transaction
import androidx.room.TypeConverters
import androidx.room.migration.Migration
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.room.Upsert
import com.therecalibrationyears.keel.domain.FlowLevel
import com.therecalibrationyears.keel.domain.SyncStatus
import java.time.Instant
import kotlinx.coroutines.flow.Flow

/**
 * A daily value imported from Health Connect (port of iOS `HealthSample`): vitals and workload,
 * one row per metric and day. Lives in its own database, apart from her records: it never mixes
 * with her entries, and backs up on its own path only if she chooses (plan §3, D2, P3b).
 */
@Entity(tableName = "health_sample", indices = [Index("typeID", "day")])
data class HealthSampleEntity(
    @PrimaryKey val id: String,
    /** Stable metric key, e.g. "heartRate", "restingHeartRate", "bodyMass". */
    val typeID: String,
    /** Start of the local day the value is for. */
    val day: Instant,
    val value: Double,
    val unit: String,
    val sourceRaw: String = "healthKit",
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    val syncStatusRaw: String = SyncStatus.SYNCED.raw,
    /**
     * The day as text, yyyy-MM-dd, fixed when it was imported (iOS `dayKey`, plan P3b): rows match
     * by it, so a new time zone doesn't make a second row for a day, and it's the day that backs up.
     * Empty only until the launch step fills it in for a row an earlier build wrote.
     */
    @ColumnInfo(defaultValue = "")
    val dayKey: String = "",
)

/** Imported activity (port of iOS `HealthActivitySample`): sleep, steps, exercise. Her own entries win per day. */
@Entity(tableName = "health_activity_sample", indices = [Index("activityID", "date")])
data class HealthActivitySampleEntity(
    @PrimaryKey val id: String,
    /** Start of the local day. */
    val date: Instant,
    val activityID: String,
    val amount: Double,
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    val syncStatusRaw: String = SyncStatus.SYNCED.raw,
    /**
     * The day as text, yyyy-MM-dd, fixed when it was imported (iOS `dayKey`, plan P3b): rows match
     * by it, so a new time zone doesn't make a second row for a day, and it's the day that backs up.
     * Empty only until the launch step fills it in for a row an earlier build wrote.
     */
    @ColumnInfo(defaultValue = "")
    val dayKey: String = "",
)

/**
 * An imported period day (port of iOS `HealthFlowSample`): shown on the Cycle screen, labelled,
 * never used for an estimate or a pattern, and never written into her own cycle entries.
 */
@Entity(tableName = "health_flow_sample", indices = [Index("date")])
data class HealthFlowSampleEntity(
    @PrimaryKey val id: String,
    /** Start of the local day. */
    val date: Instant,
    val flowRaw: String = FlowLevel.UNSPECIFIED.raw,
    val ownerID: String,
    val createdAt: Instant,
    val updatedAt: Instant,
    val deletedAt: Instant? = null,
    val syncStatusRaw: String = SyncStatus.SYNCED.raw,
    /**
     * The day as text, yyyy-MM-dd, fixed when it was imported (iOS `dayKey`, plan P3b): rows match
     * by it, so a new time zone doesn't make a second row for a day, and it's the day that backs up.
     * Empty only until the launch step fills it in for a row an earlier build wrote.
     */
    @ColumnInfo(defaultValue = "")
    val dayKey: String = "",
) {
    val flowLevel: FlowLevel get() = FlowLevel.fromRaw(flowRaw)
}

@Dao
interface HealthSampleDao {
    /** Every row, removed ones included (a backup is a faithful snapshot). */
    @Query("SELECT * FROM health_sample ORDER BY day, typeID")
    suspend fun all(): List<HealthSampleEntity>

    @Query("SELECT * FROM health_sample WHERE deletedAt IS NULL AND typeID = :typeID")
    suspend fun liveOfType(typeID: String): List<HealthSampleEntity>

    @Query("SELECT * FROM health_sample WHERE deletedAt IS NULL ORDER BY day")
    fun observeLive(): Flow<List<HealthSampleEntity>>

    @Query("SELECT COUNT(*) FROM health_sample WHERE deletedAt IS NULL")
    fun observeLiveCount(): Flow<Int>

    @Insert suspend fun insertAll(rows: List<HealthSampleEntity>)
    @Upsert suspend fun upsertAll(rows: List<HealthSampleEntity>)

    /** Readings Keel no longer imports (iOS `discontinuedVitalTypeIDs`) and old `symptom.*` rows. */
    @Query("DELETE FROM health_sample WHERE typeID IN (:typeIDs) OR typeID LIKE 'symptom.%'")
    suspend fun deleteDiscontinued(typeIDs: List<String>): Int

    @Query("DELETE FROM health_sample")
    suspend fun deleteAll(): Int
}

@Dao
interface HealthActivityDao {
    @Query("SELECT * FROM health_activity_sample WHERE deletedAt IS NULL AND activityID = :activityID")
    suspend fun liveOf(activityID: String): List<HealthActivitySampleEntity>

    @Query("SELECT * FROM health_activity_sample WHERE deletedAt IS NULL ORDER BY date")
    fun observeLive(): Flow<List<HealthActivitySampleEntity>>

    @Query("SELECT * FROM health_activity_sample WHERE deletedAt IS NULL AND activityID = :activityID ORDER BY date")
    fun observeLiveOf(activityID: String): Flow<List<HealthActivitySampleEntity>>

    @Query("SELECT COUNT(*) FROM health_activity_sample WHERE deletedAt IS NULL")
    fun observeLiveCount(): Flow<Int>

    @Upsert suspend fun upsertAll(rows: List<HealthActivitySampleEntity>)

    /** Mindful minutes are no longer imported (iOS): only the imported copies go. */
    @Query("DELETE FROM health_activity_sample WHERE activityID = 'meditation'")
    suspend fun deleteDiscontinued(): Int

    @Query("DELETE FROM health_activity_sample")
    suspend fun deleteAll(): Int
}

@Dao
interface HealthFlowDao {
    @Query("SELECT * FROM health_flow_sample WHERE deletedAt IS NULL ORDER BY date")
    suspend fun live(): List<HealthFlowSampleEntity>

    @Query("SELECT * FROM health_flow_sample WHERE deletedAt IS NULL ORDER BY date")
    fun observeLive(): Flow<List<HealthFlowSampleEntity>>

    @Query("SELECT COUNT(*) FROM health_flow_sample WHERE deletedAt IS NULL")
    fun observeLiveCount(): Flow<Int>

    @Upsert suspend fun upsertAll(rows: List<HealthFlowSampleEntity>)

    @Query("DELETE FROM health_flow_sample WHERE id IN (:ids)")
    suspend fun delete(ids: List<String>): Int

    @Query("DELETE FROM health_flow_sample")
    suspend fun deleteAll(): Int
}

/**
 * What the Health Connect backup reads and writes (plan §3, §6, P3b): her rows waiting to go up,
 * marking a sent row synced only if Health Connect hasn't revised it since (R8), queueing every row
 * when she turns the backup on, moving rows to her account when she signs in, and the launch step
 * that gives rows from earlier builds their day and key's id ([com.therecalibrationyears.keel.data.sync.HealthKeys]).
 */
@Dao
interface HealthSyncDao {
    @Query("SELECT * FROM health_sample WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload' AND deletedAt IS NULL AND dayKey != ''")
    suspend fun pendingSamples(owner: String): List<HealthSampleEntity>

    @Query("SELECT * FROM health_activity_sample WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload' AND deletedAt IS NULL AND dayKey != ''")
    suspend fun pendingActivity(owner: String): List<HealthActivitySampleEntity>

    @Query("SELECT * FROM health_flow_sample WHERE ownerID = :owner AND syncStatusRaw = 'pendingUpload' AND deletedAt IS NULL AND dayKey != ''")
    suspend fun pendingFlow(owner: String): List<HealthFlowSampleEntity>

    @Query("UPDATE health_sample SET syncStatusRaw = 'synced' WHERE id = :id AND updatedAt = :sent")
    suspend fun sentSample(id: String, sent: Instant): Int

    @Query("UPDATE health_activity_sample SET syncStatusRaw = 'synced' WHERE id = :id AND updatedAt = :sent")
    suspend fun sentActivity(id: String, sent: Instant): Int

    @Query("UPDATE health_flow_sample SET syncStatusRaw = 'synced' WHERE id = :id AND updatedAt = :sent")
    suspend fun sentFlow(id: String, sent: Instant): Int

    @Transaction
    suspend fun queueEverything() {
        queueSamples(); queueActivity(); queueFlow()
    }

    @Query("UPDATE health_sample SET syncStatusRaw = 'pendingUpload'") suspend fun queueSamples(): Int
    @Query("UPDATE health_activity_sample SET syncStatusRaw = 'pendingUpload'") suspend fun queueActivity(): Int
    @Query("UPDATE health_flow_sample SET syncStatusRaw = 'pendingUpload'") suspend fun queueFlow(): Int

    /** These rows go up again (a deletion just took the server's copies of their ids). */
    @Transaction
    suspend fun queueIds(ids: List<String>) {
        if (ids.isEmpty()) return
        requeueSamples(ids); requeueActivity(ids); requeueFlow(ids)
    }

    @Query("UPDATE health_sample SET syncStatusRaw = 'pendingUpload' WHERE id IN (:ids)") suspend fun requeueSamples(ids: List<String>): Int
    @Query("UPDATE health_activity_sample SET syncStatusRaw = 'pendingUpload' WHERE id IN (:ids)") suspend fun requeueActivity(ids: List<String>): Int
    @Query("UPDATE health_flow_sample SET syncStatusRaw = 'pendingUpload' WHERE id IN (:ids)") suspend fun requeueFlow(ids: List<String>): Int

    /** Signing in: every row is hers, under her account, with its time kept (R9). */
    @Transaction
    suspend fun adopt(account: String): Int = adoptSamples(account) + adoptActivity(account) + adoptFlow(account)

    @Query("UPDATE health_sample SET ownerID = :account") suspend fun adoptSamples(account: String): Int
    @Query("UPDATE health_activity_sample SET ownerID = :account") suspend fun adoptActivity(account: String): Int
    @Query("UPDATE health_flow_sample SET ownerID = :account") suspend fun adoptFlow(account: String): Int

    /** Rows imported while she was signing in, with this phone's local id: hers too (each pass). */
    @Transaction
    suspend fun adoptStrays(account: String): Int = adoptStraySamples(account) + adoptStrayActivity(account) + adoptStrayFlow(account)

    @Query("UPDATE health_sample SET ownerID = :account WHERE ownerID != :account") suspend fun adoptStraySamples(account: String): Int
    @Query("UPDATE health_activity_sample SET ownerID = :account WHERE ownerID != :account") suspend fun adoptStrayActivity(account: String): Int
    @Query("UPDATE health_flow_sample SET ownerID = :account WHERE ownerID != :account") suspend fun adoptStrayFlow(account: String): Int

    @Query("SELECT COUNT(*) FROM health_sample WHERE ownerID = :owner") suspend fun countSamples(owner: String): Int
    @Query("SELECT COUNT(*) FROM health_activity_sample WHERE ownerID = :owner") suspend fun countActivity(owner: String): Int
    @Query("SELECT COUNT(*) FROM health_flow_sample WHERE ownerID = :owner") suspend fun countFlow(owner: String): Int

    @Query("SELECT * FROM health_sample") suspend fun allSamples(): List<HealthSampleEntity>
    @Query("SELECT * FROM health_activity_sample") suspend fun allActivity(): List<HealthActivitySampleEntity>
    @Query("SELECT * FROM health_flow_sample") suspend fun allFlow(): List<HealthFlowSampleEntity>

    @Query("DELETE FROM health_sample WHERE id IN (:ids)") suspend fun deleteSamples(ids: List<String>)
    @Query("DELETE FROM health_activity_sample WHERE id IN (:ids)") suspend fun deleteActivity(ids: List<String>)
    @Query("DELETE FROM health_flow_sample WHERE id IN (:ids)") suspend fun deleteFlow(ids: List<String>)

    @Upsert suspend fun putSamples(rows: List<HealthSampleEntity>)
    @Upsert suspend fun putActivity(rows: List<HealthActivitySampleEntity>)
    @Upsert suspend fun putFlow(rows: List<HealthFlowSampleEntity>)

    /** The launch step's result in one transaction: duplicates and old ids out, keyed rows in. */
    @Transaction
    suspend fun rekey(
        samples: Pair<List<String>, List<HealthSampleEntity>>,
        activity: Pair<List<String>, List<HealthActivitySampleEntity>>,
        flow: Pair<List<String>, List<HealthFlowSampleEntity>>,
    ) {
        if (samples.first.isNotEmpty()) deleteSamples(samples.first)
        if (activity.first.isNotEmpty()) deleteActivity(activity.first)
        if (flow.first.isNotEmpty()) deleteFlow(flow.first)
        if (samples.second.isNotEmpty()) putSamples(samples.second)
        if (activity.second.isNotEmpty()) putActivity(activity.second)
        if (flow.second.isNotEmpty()) putFlow(flow.second)
    }
}

/** Imported health data (port of the iOS "health" SwiftData store). */
@Database(
    entities = [HealthSampleEntity::class, HealthActivitySampleEntity::class, HealthFlowSampleEntity::class],
    version = 2,
    exportSchema = true,
)
@TypeConverters(Converters::class)
abstract class HealthDatabase : RoomDatabase() {
    abstract fun samples(): HealthSampleDao
    abstract fun activity(): HealthActivityDao
    abstract fun flow(): HealthFlowDao
    abstract fun sync(): HealthSyncDao

    companion object {
        const val FILE_NAME = "keel-health.db"

        /**
         * Version 2 (P3b): each row's day as text (`dayKey`), empty until the launch step
         * (`HealthKeys.giveRowsTheirKeys`) gives it the day its date falls on here, and the key's id.
         */
        private val MIGRATION_1_2 = object : Migration(1, 2) {
            override fun migrate(db: SupportSQLiteDatabase) {
                for (table in listOf("health_sample", "health_activity_sample", "health_flow_sample")) { // not-copy: SQL
                    db.execSQL("ALTER TABLE `$table` ADD COLUMN `dayKey` TEXT NOT NULL DEFAULT ''") // not-copy: SQL
                }
            }
        }

        /**
         * One step from each version to the next, oldest first (plan P1f). Version 1 is what
         * every build up to versionCode 8 wrote; a schema change bumps the version and adds its step
         * here, never a destructive reset. `SchemaVersionTests` checks every step is here.
         */
        val MIGRATIONS: Array<Migration> = arrayOf(MIGRATION_1_2)

        /**
         * The database at [name] (a file name in the app's databases folder, or a full path in
         * tests). It isn't opened until first used; `StoreOpener` opens it at launch. A file
         * SQLite reports as corrupt is kept as it is ([KeepCorruptFilesOpenHelperFactory]).
         */
        fun open(context: Context, name: String = FILE_NAME): HealthDatabase =
            Room.databaseBuilder(context, HealthDatabase::class.java, name)
                .openHelperFactory(KeepCorruptFilesOpenHelperFactory())
                .addMigrations(*MIGRATIONS)
                .build()

        fun inMemory(context: Context): HealthDatabase =
            Room.inMemoryDatabaseBuilder(context, HealthDatabase::class.java).build()
    }
}
