package com.therecalibrationyears.keel.data

import android.content.Context
import android.database.sqlite.SQLiteDatabase
import android.util.Log
import androidx.room.RoomDatabase
import com.therecalibrationyears.keel.data.db.HealthDatabase
import com.therecalibrationyears.keel.data.db.MainDatabase
import com.therecalibrationyears.keel.domain.StoreOpening
import java.io.File
import java.io.IOException
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

/**
 * Opens her two databases at launch (port of iOS `KeelSchema.openStores`). This NEVER deletes
 * her records. A database can fail to open while everything in it is intact: a damaged file, a
 * phone too full for a migration, a schema this build can't read. If the health database is the
 * one that won't open, it is rebuilt (the next Health Connect sync refills it) and her records
 * open as normal; if her records won't open, the app shows the recovery screen and the files
 * stay exactly as they are.
 *
 * [folder] puts both databases in one folder (tests); null is the app's real databases folder,
 * under the same file names every build has used.
 */
class StoreOpener(private val context: Context, private val folder: File? = null) {
    private val mainName = folder?.resolve(MainDatabase.FILE_NAME)?.path ?: MainDatabase.FILE_NAME
    private val healthName = folder?.resolve(HealthDatabase.FILE_NAME)?.path ?: HealthDatabase.FILE_NAME
    private val mainFile: File get() = context.getDatabasePath(mainName)
    private val healthFile: File get() = context.getDatabasePath(healthName)

    fun open(): StoreOpening.Outcome<MainDatabase, HealthDatabase> {
        val outcome = StoreOpening.open(
            openMain = { MainDatabase.open(context, mainName).openNow() },
            openHealth = { HealthDatabase.open(context, healthName).openNow() },
            closeMain = { it.close() },
            discardHealthStore = { SQLiteDatabase.deleteDatabase(healthFile) },
            classify = { error -> StoreOpening.reason(describe(error), availableBytes()) },
        )
        when (outcome) {
            is StoreOpening.Outcome.Opened -> if (outcome.rebuiltHealthStore) {
                Log.e(TAG, "Health database could not be opened; rebuilt it (Health Connect refills it). Her records are untouched.") // not-copy: log
            }
            is StoreOpening.Outcome.Failed -> Log.e(TAG, "Databases could not be opened (${outcome.failure.detail}). Nothing was deleted.") // not-copy: log
        }
        return outcome
    }

    /**
     * "Start fresh" on the recovery screen, only ever at her request: move both databases (with
     * their -wal and -shm files, which hold committed rows) into a dated folder under "Set
     * aside", so Keel opens empty while her old records stay on this phone for support to
     * recover. Moves, never deletes. Returns the folder they went to.
     */
    fun setAside(now: LocalDateTime = LocalDateTime.now()): File {
        val destination = mainFile.parentFile!!.resolve(SET_ASIDE).resolve(STAMP.format(now))
        if (!destination.isDirectory && !destination.mkdirs()) throw IOException("Couldn't make $destination") // not-copy: exception
        for (database in listOf(mainFile, healthFile)) {
            for (file in sidecars(database).filter { it.exists() }) {
                if (!file.renameTo(destination.resolve(file.name))) throw IOException("Couldn't move $file") // not-copy: exception
            }
        }
        return destination
    }

    /**
     * "Delete all my data": the copies Start fresh set aside are her records too, so they go with
     * everything else. Only ever at her request, after she has confirmed.
     */
    fun deleteSetAside() {
        mainFile.parentFile?.resolve(SET_ASIDE)?.deleteRecursively()
    }

    /** Opens the file now (Room otherwise waits for the first query), running Room's checks and migrations. */
    private fun <T : RoomDatabase> T.openNow(): T = try {
        openHelper.writableDatabase
        this
    } catch (e: Exception) {
        close()
        throw e
    }

    /** The error and its causes, class names included, for [StoreOpening.reason] and the log. */
    private fun describe(error: Throwable): String =
        generateSequence(error) { it.cause }.take(8).joinToString(" <- ") { it.toString() }

    /** Free space where the databases live (null if unknown). */
    private fun availableBytes(): Long? =
        (mainFile.parentFile?.takeIf { it.isDirectory } ?: context.filesDir).usableSpace.takeIf { it > 0 }

    /** A SQLite database file and the files SQLite keeps beside it. */
    private fun sidecars(database: File): List<File> =
        listOf("", "-wal", "-shm", "-journal").map { File(database.path + it) }

    companion object {
        const val SET_ASIDE = "Set aside" // not-copy: folder name, as iOS
        private const val TAG = "KeelStore" // not-copy: log tag
        private val STAMP = DateTimeFormatter.ofPattern("yyyy-MM-dd HHmmss")
    }
}
