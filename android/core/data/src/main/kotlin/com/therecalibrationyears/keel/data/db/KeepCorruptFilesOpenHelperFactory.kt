package com.therecalibrationyears.keel.data.db

import android.util.Log
import androidx.sqlite.db.SupportSQLiteDatabase
import androidx.sqlite.db.SupportSQLiteOpenHelper
import androidx.sqlite.db.framework.FrameworkSQLiteOpenHelperFactory

/**
 * Room's SQLite helper, except that it never deletes a database file. AndroidX's default
 * (`SupportSQLiteOpenHelper.Callback.onCorruption`) deletes the file the moment SQLite reports
 * it corrupt, at open or in the middle of a query, and Room then starts again empty.
 * Reproduced on 20 Dec 2026: a damaged header on keel-main.db logged "deleting the database
 * file" and Keel opened at onboarding with her records gone (the bug iOS had until build 60).
 *
 * Here a corrupt file stays exactly as it is: the open fails, launch shows the recovery screen
 * (`StoreOpener`), and the file is there for support or a later fix. Everything else passes
 * straight through to Room's own callback.
 */
class KeepCorruptFilesOpenHelperFactory(
    private val delegate: SupportSQLiteOpenHelper.Factory = FrameworkSQLiteOpenHelperFactory(),
) : SupportSQLiteOpenHelper.Factory {

    override fun create(configuration: SupportSQLiteOpenHelper.Configuration): SupportSQLiteOpenHelper {
        val room = configuration.callback
        val keeping = object : SupportSQLiteOpenHelper.Callback(room.version) {
            override fun onConfigure(db: SupportSQLiteDatabase) = room.onConfigure(db)
            override fun onCreate(db: SupportSQLiteDatabase) = room.onCreate(db)
            override fun onUpgrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) =
                room.onUpgrade(db, oldVersion, newVersion)
            override fun onDowngrade(db: SupportSQLiteDatabase, oldVersion: Int, newVersion: Int) =
                room.onDowngrade(db, oldVersion, newVersion)
            override fun onOpen(db: SupportSQLiteDatabase) = room.onOpen(db)

            override fun onCorruption(db: SupportSQLiteDatabase) {
                Log.e(TAG, "SQLite reported corruption in ${db.path}; the file is kept as it is") // not-copy: log
            }
        }
        return delegate.create(
            SupportSQLiteOpenHelper.Configuration(
                configuration.context, configuration.name, keeping,
                configuration.useNoBackupDirectory,
                allowDataLossOnRecovery = false, // AndroidX would otherwise delete the file to recover
            ),
        )
    }

    private companion object {
        const val TAG = "KeelStore" // not-copy: log tag
    }
}
