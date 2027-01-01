package com.therecalibrationyears.keel.supabase

import com.therecalibrationyears.keel.sync.AccountProvider
import com.therecalibrationyears.keel.sync.DeletionStatus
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
import io.github.jan.supabase.auth.exception.AuthRestException
import io.github.jan.supabase.auth.exception.AuthWeakPasswordException
import io.github.jan.supabase.auth.status.SessionStatus
import io.github.jan.supabase.auth.user.UserSession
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
import io.ktor.client.request.setBody
import io.ktor.client.statement.HttpResponse
import io.ktor.client.statement.bodyAsText
import io.ktor.http.ContentType
import io.ktor.http.contentType
import java.io.IOException
import kotlin.coroutines.cancellation.CancellationException
import kotlin.time.Clock
import kotlin.time.Duration.Companion.seconds
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.put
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
            // Renewing is validSession's alone: the SDK's own refresh forgets the session on any
            // refusal outside its few "network" statuses (a rate limit included), and she'd read as
            // signed out for a busy server (P3c, third review).
            alwaysAutoRefresh = false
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

    /**
     * Waits until the SDK has started. Its start-up ends by marking the client signed out if it's
     * still starting, as a check and then a write, so a session stored in between is overwritten
     * (found by a flaky test that stored one the moment the client was made, 1 Jan 2027). A sign-in's
     * round trip outlasts start-up, so the app is unlikely to meet it, but waiting costs nothing:
     * nothing signs in, out or reads the session before this.
     */
    suspend fun ready() = client.auth.awaitInitialization()

    /** Her account id once the stored session has loaded (it loads in the background at a cold start). */
    suspend fun loadedAccountId(): String? {
        ready()
        return accountId
    }

    /**
     * Her session, renewed first if it has expired (iOS `validSession`). [SyncError.SignedOut] only
     * when there's none or the server refused to renew it (the SDK then clears it); no connection, a
     * server error or a session still loading is [SyncError.Offline], since the session may be fine.
     * The SDK would otherwise send a request with whatever token it has, and a 401 then says nothing
     * about why (P3c review).
     */
    suspend fun validSession(): UserSession {
        ready()
        val session = when (val status = client.auth.sessionStatus.value) {
            is SessionStatus.Authenticated -> status.session
            is SessionStatus.NotAuthenticated -> throw SyncError.SignedOut()
            // Renewing failed for now (the SDK keeps trying), or it hasn't loaded yet.
            is SessionStatus.RefreshFailure, is SessionStatus.Initializing -> throw SyncError.Offline()
        }
        if (session.expiresAt > Clock.System.now() + 30.seconds) return session
        try {
            client.auth.refreshCurrentSession()
        } catch (e: CancellationException) {
            throw e
        } catch (e: RestException) {
            // Only Auth's own refusal ends the session: it names an error in snake case. A server
            // error, a rate limit or a gateway's page is no answer; the SDK reads an unreadable body
            // as an AuthRestException named "Unknown error" (fourth review).
            if (isOffline(e.statusCode) || e !is AuthRestException || !AUTH_CODE.matches(e.error)) throw SyncError.Offline()
            client.auth.clearSession()
            throw SyncError.SignedOut()
        } catch (e: Exception) {
            throw SyncError.Offline()
        }
        return client.auth.currentSessionOrNull() ?: throw SyncError.SignedOut()
    }

    /** Signs out here even with no connection: the session is cleared whatever the server says. */
    suspend fun signOutHere() {
        ready()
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

/** How Auth names its errors (refresh_token_not_found, session_not_found, …). */
private val AUTH_CODE = Regex("^[a-z][a-z0-9_]*$")

/** A status that means the server didn't answer the question: try again later. */
internal fun isOffline(status: Int): Boolean = status == 401 || status == 408 || status == 429 || status in 500..599

/**
 * What a failed request means to the engine: no answer worth having yet (try again later), or a
 * refusal. A server error, a rate limit or a timeout is the first: the server didn't answer the
 * question. So is a 401: her session is checked before every request
 * ([SupabaseBackend.validSession]), so a token turned down after that is one that expired on the
 * way, not one the server ended (P3c review).
 */
internal fun syncError(e: Throwable): Throwable = when (e) {
    is CancellationException, is SyncError -> e
    is HttpRequestException, is HttpRequestTimeoutException, is IOException -> SyncError.Offline()
    is RestException -> if (isOffline(e.statusCode)) SyncError.Offline() else SyncError.Refused("${e.error}: ${e.description ?: ""}")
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

    /** Her account, from a session checked (and renewed if need be) just now. */
    private suspend fun account(): String {
        val id = backend.validSession().user?.id?.lowercase() ?: backend.accountId ?: throw SyncError.SignedOut()
        if (expected != null && id != expected) throw SyncError.SignedOut()
        return id
    }

    private fun rows(result: io.github.jan.supabase.postgrest.result.PostgrestResult): List<SyncRow> =
        result.decodeList<JsonObject>().map(JsonValue::row)

    override suspend fun config(): SyncConfig = asSync {
        // Her session first: with a token that expired the SDK renews inside the request, and a
        // failure there says nothing about why (P3c, third review).
        account()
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

    override suspend fun deleteAccount(ticket: String) {
        account()
        try {
            invoke("delete-account", ticket)
        } catch (e: RestException) {
            if (e.statusCode == 409) throw SyncError.Refused("not_deleted") // not-copy: error (the server answered: nothing deleted)
            throw syncError(e)
        } catch (e: Throwable) {
            throw syncError(e)
        }
        backend.signOutHere()
    }

    override suspend fun deletionStatus(ticket: String): DeletionStatus {
        val status = asSync {
            val answer = Json.parseToJsonElement(invoke("deletion-status", ticket).bodyAsText()).jsonObject
            DeletionStatus.fromRaw(answer["status"]?.jsonPrimitive?.content) ?: throw SyncError.Refused("unexpected answer") // not-copy: error
        }
        // Gone: the session kept here is for an account that no longer exists.
        if (status == DeletionStatus.DELETED) backend.signOutHere()
        return status
    }

    private suspend fun invoke(function: String, ticket: String): HttpResponse = client.functions.invoke(function) {
        contentType(ContentType.Application.Json)
        setBody(buildJsonObject { put("ticket", ticket) }.toString())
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

    /**
     * Signing in, a refusal is the server's answer (wrong password, unconfirmed address), not a lost
     * session. No connection, a server error or a rate limit is offline: trying again may work (P3c
     * review). A weak password is its own answer.
     */
    private suspend fun <T> accountError(work: suspend () -> T): T = try {
        work()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        throw when (e) {
            is SyncError -> e
            is AuthWeakPasswordException -> SyncError.WeakPassword()
            is HttpRequestException, is HttpRequestTimeoutException, is IOException -> SyncError.Offline()
            is RestException -> if (e.statusCode != 401 && isOffline(e.statusCode)) SyncError.Offline() else SyncError.Refused(e.toString())
            else -> SyncError.Refused(e.toString())
        }
    }
}
