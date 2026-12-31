package com.therecalibrationyears.keel.supabase

import com.therecalibrationyears.keel.sync.AccountProvider
import com.therecalibrationyears.keel.sync.JsonValue
import com.therecalibrationyears.keel.sync.RemoteRecord
import com.therecalibrationyears.keel.sync.SignUpResult
import com.therecalibrationyears.keel.sync.SyncConfig
import com.therecalibrationyears.keel.sync.SyncCount
import com.therecalibrationyears.keel.sync.SyncError
import com.therecalibrationyears.keel.sync.SyncProvider
import com.therecalibrationyears.keel.sync.SyncRow
import com.therecalibrationyears.keel.sync.SyncTables
import com.therecalibrationyears.keel.sync.SyncWire
import io.github.jan.supabase.SupabaseClient
import io.github.jan.supabase.auth.Auth
import io.github.jan.supabase.auth.MemoryCodeVerifierCache
import io.github.jan.supabase.auth.MemorySessionManager
import io.github.jan.supabase.auth.SessionManager
import io.github.jan.supabase.auth.SignOutScope
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.providers.builtin.Email
import io.github.jan.supabase.createSupabaseClient
import io.github.jan.supabase.exceptions.HttpRequestException
import io.github.jan.supabase.exceptions.RestException
import io.github.jan.supabase.functions.Functions
import io.github.jan.supabase.functions.functions
import io.github.jan.supabase.postgrest.Postgrest
import io.github.jan.supabase.postgrest.from
import io.github.jan.supabase.postgrest.postgrest
import io.github.jan.supabase.postgrest.query.Columns
import io.github.jan.supabase.postgrest.query.Order
import io.ktor.client.engine.okhttp.OkHttp
import io.ktor.client.plugins.HttpRequestTimeoutException
import java.io.IOException
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonPrimitive

// Supabase, and only here (plan §10, P3c; iOS Keel/Persistence/Sync/Supabase/): the project's client,
// the sync provider and the account provider over it. The app sees SyncProvider and AccountProvider.

/** One Supabase project: its client, signed in as her (or not yet). */
class SupabaseBackend(
    url: String,
    key: String,
    /** Her session: the SDK's own storage in the app, memory in tests (two phones in one process). */
    sessionManager: SessionManager? = null,
) {
    val client: SupabaseClient = createSupabaseClient(supabaseUrl = url, supabaseKey = key) {
        httpEngine = OkHttp.create()
        install(Auth) {
            // Never tied to the app being on screen: with the SDK's lifecycle hooks the session reads
            // as gone whenever Keel is in the background, where the sync jobs run (P3c review).
            enableLifecycleCallbacks = false
            if (sessionManager != null) {
                // Nothing kept on the phone: the session and the sign-in code verifier in memory.
                this.sessionManager = sessionManager
                codeVerifierCache = MemoryCodeVerifierCache()
                autoLoadFromStorage = false
            }
        }
        install(Postgrest)
        install(Functions)
    }

    /** Her account id while a session is stored (lower case, as the server writes `owner_id`). */
    val accountId: String? get() = client.auth.currentUserOrNull()?.id?.lowercase()

    /** Her account id once the stored session has loaded (it loads in the background at a cold start). */
    suspend fun loadedAccountId(): String? {
        client.auth.awaitInitialization()
        return accountId
    }

    /** Signs out here even with no connection: the session is cleared whatever the server says. */
    suspend fun signOutHere() {
        try {
            client.auth.signOut(SignOutScope.LOCAL)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
        } finally {
            client.auth.clearSession()
        }
    }

    companion object {
        /** A backend whose session lives in memory only (tests). */
        fun inMemory(url: String, key: String) = SupabaseBackend(url, key, MemorySessionManager())
    }
}

/**
 * What a failed request means to the engine: no answer worth having yet (try again later), her
 * session gone, or a refusal. A server error, a rate limit or a timeout is the first: the server
 * didn't answer the question (P3c review).
 */
internal fun syncError(e: Throwable): Throwable = when (e) {
    is CancellationException, is SyncError -> e
    is HttpRequestException, is HttpRequestTimeoutException, is IOException -> SyncError.Offline()
    is RestException -> when (e.statusCode) {
        408, 429, in 500..599 -> SyncError.Offline()
        401 -> SyncError.SignedOut()
        else -> SyncError.Refused("${e.error}: ${e.description ?: ""}")
    }
    else -> SyncError.Refused(e.toString())
}

/** Ids per request: each is about 39 characters of the URL, and supabase-kt refuses one over 8,000. */
internal const val IDS_PER_REQUEST = 100

private suspend fun <T> asSync(work: suspend () -> T): T = try {
    work()
} catch (e: Throwable) {
    throw syncError(e)
}

private fun SyncRow.toJson(): JsonObject = JsonObject(mapValues { it.value.toElement() })

/**
 * [SyncProvider] over the Data API (plan §10, P2's contract; iOS `SupabaseSyncProvider`): rows go
 * through [SyncWire] both ways, exactly as the fake sends them, and the server's write trigger and
 * row-level security decide what's kept. It acts as the signed-in account and fails if there's none.
 */
class SupabaseSyncProvider(
    private val backend: SupabaseBackend,
    /** The account the engine signed in as; a session for any other is refused (P3c review). */
    account: String? = null,
) : SyncProvider {
    private val client get() = backend.client
    private val expected = account?.lowercase()

    private suspend fun account(): String {
        val id = backend.loadedAccountId()
        if (id == null || (expected != null && id != expected)) throw SyncError.SignedOut()
        return id
    }

    private fun rows(result: io.github.jan.supabase.postgrest.result.PostgrestResult): List<SyncRow> =
        result.decodeList<JsonObject>().map(JsonValue::row)

    override suspend fun config(): SyncConfig = asSync {
        val row = client.from("app_config").select(Columns.list("sync_enabled", "min_app_version")).decodeSingle<JsonObject>()
        SyncConfig(
            syncEnabled = row["sync_enabled"]?.jsonPrimitive?.content == "true",
            minAppVersion = row["min_app_version"]?.jsonPrimitive?.content ?: "",
        )
    }

    override suspend fun push(table: String, records: List<RemoteRecord>): List<RemoteRecord> {
        if (records.isEmpty()) return emptyList()
        account()
        return asSync {
            // merge-duplicates on (owner_id, id), returning what the server kept: a row it dropped
            // for a newer copy isn't returned (P2).
            val result = client.from(table).upsert(JsonArray(records.map { SyncWire.row(it).toJson() })) {
                onConflict = "owner_id,id" // not-copy: column list
                select()
            }
            rows(result).map { SyncWire.record(it, table) }
        }
    }

    override suspend fun pull(table: String, after: Long, limit: Int): List<RemoteRecord> {
        account()
        return asSync {
            val result = client.from(table).select {
                filter { gt("server_seq", after) }
                order("server_seq", Order.ASCENDING)
                limit(limit.toLong())
            }
            rows(result).map { SyncWire.record(it, table) }
        }
    }

    override suspend fun fetch(table: String, ids: List<String>): List<RemoteRecord> {
        if (ids.isEmpty()) return emptyList()
        account()
        return asSync {
            ids.chunked(IDS_PER_REQUEST).flatMap { chunk ->
                rows(client.from(table).select { filter { isIn("id", chunk) } }).map { SyncWire.record(it, table) }
            }
        }
    }

    override suspend fun counts(): Map<String, SyncCount> {
        account()
        return asSync {
            client.postgrest.rpc("sync_counts").decodeList<JsonObject>().associate { row ->
                row.getValue("table_name").jsonPrimitive.content to
                    SyncCount(row.getValue("live").jsonPrimitive.int, row.getValue("tombstones").jsonPrimitive.int)
            }
        }
    }

    override suspend fun pushHealth(table: String, records: List<RemoteRecord>) {
        if (records.isEmpty()) return
        account()
        asSync {
            client.from(table).upsert(JsonArray(records.map { SyncWire.row(it).toJson() })) { onConflict = "owner_id,id" } // not-copy: column list
        }
    }

    override suspend fun deleteHealth(table: String, ids: List<String>) {
        if (ids.isEmpty()) return
        account()
        asSync { ids.chunked(IDS_PER_REQUEST).forEach { chunk -> client.from(table).delete { filter { isIn("id", chunk) } } } }
    }

    override suspend fun deleteAllHealth() {
        val account = account()
        asSync { SyncTables.health.forEach { client.from(it.name).delete { filter { eq("owner_id", account) } } } }
    }

    override suspend fun deleteAccount() {
        account()
        asSync { client.functions.invoke("delete-account") }
        backend.signOutHere()
    }
}

/** [AccountProvider] over Supabase Auth (email and password; Apple and Google come with their keys). */
class SupabaseAccountProvider(private val backend: SupabaseBackend) : AccountProvider {
    override val accountId: String? get() = backend.accountId

    override suspend fun signIn(email: String, password: String): String = accountError {
        // Any session left from before goes first, so the account returned is this one (P3c review).
        backend.signOutHere()
        backend.client.auth.signInWith(Email) {
            this.email = email
            this.password = password
        }
        backend.accountId ?: throw SyncError.Refused("no session after signing in") // not-copy: error
    }

    override suspend fun signUp(email: String, password: String): SignUpResult = accountError {
        // With "Confirm email" on no session comes back: an old one must not read as the new account.
        backend.signOutHere()
        backend.client.auth.signUpWith(Email) {
            this.email = email
            this.password = password
        }
        backend.accountId?.let { SignUpResult.SignedIn(it) } ?: SignUpResult.ConfirmEmail
    }

    override suspend fun resetPassword(email: String) = accountError { backend.client.auth.resetPasswordForEmail(email) }

    override suspend fun signOut() = backend.signOutHere()

    /** Signing in, a refusal is the server's answer (wrong password, unconfirmed address), not a lost session. */
    private suspend fun <T> accountError(work: suspend () -> T): T = try {
        work()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        throw when (e) {
            is SyncError -> e
            is HttpRequestException, is HttpRequestTimeoutException, is IOException -> SyncError.Offline()
            else -> SyncError.Refused(e.toString())
        }
    }
}
