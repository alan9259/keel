package com.therecalibrationyears.keel.supabase

import com.sun.net.httpserver.HttpServer
import com.therecalibrationyears.keel.sync.DeletionStatus
import com.therecalibrationyears.keel.sync.DeletionTicket
import com.therecalibrationyears.keel.sync.SyncError
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import java.net.InetSocketAddress
import java.net.URI
import java.util.Collections
import java.util.UUID
import kotlin.time.Clock
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The providers against a server this test answers for (plan P3c, its re-review; iOS
 * `SupabaseProviderOfflineTests`): the real SDK, every request answered by a local HTTP server, so
 * what's checked is how each answer reaches the engine. Above all, only a definitive answer may read
 * as signed out: a token that can't be renewed right now is offline (the re-review found it read as
 * signed out, and a lost deletion reply then counted as done).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SupabaseProviderOfflineTests {
    private val account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"
    private lateinit var server: HttpServer
    private val seen: MutableList<URI> = Collections.synchronizedList(mutableListOf())
    /** The status and body for a request, by its path and query. */
    @Volatile private var answer: (URI) -> Pair<Int, String> = { 500 to "{}" }

    @Before fun start() {
        server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0)
        server.createContext("/") { exchange ->
            seen += exchange.requestURI
            exchange.requestBody.readAllBytes()
            val (status, body) = answer(exchange.requestURI)
            val bytes = body.toByteArray()
            exchange.responseHeaders.add("Content-Type", "application/json")
            exchange.sendResponseHeaders(status, if (bytes.isEmpty()) -1 else bytes.size.toLong())
            if (bytes.isNotEmpty()) exchange.responseBody.use { it.write(bytes) }
            exchange.close()
        }
        server.start()
    }

    @After fun stop() = server.stop(0)

    private val url get() = "http://127.0.0.1:${server.address.port}"
    private val paths get() = synchronized(seen) { seen.map { it.path } }

    private suspend fun backend(session: Boolean = true, expired: Boolean = false, url: String = this.url): SupabaseBackend {
        val backend = SupabaseBackend.inMemory(url, "sb_publishable_offline-test")
        backend.ready()   // a session stored while the SDK is still starting can be overwritten ([SupabaseBackend.ready])
        if (session) {
            val now = Clock.System.now()
            backend.client.auth.importSession(
                UserSession(
                    accessToken = "test-access-token", refreshToken = "test-refresh-token", expiresIn = 3600, tokenType = "bearer",
                    user = UserInfo(aud = "authenticated", id = account),
                    expiresAt = if (expired) now - 60.seconds else now + 3600.seconds,
                ),
                autoRefresh = false,
            )
        }
        return backend
    }

    private suspend fun failure(work: suspend () -> Unit): SyncError {
        try {
            work()
        } catch (e: SyncError) {
            return e
        }
        fail("expected a failure")
        error("unreachable") // not-copy: test
    }

    private val refreshRefused = """{"error_code":"refresh_token_not_found","error":"refresh_token_not_found","msg":"Invalid Refresh Token: Refresh Token Not Found"}"""

    // Her session

    /** The re-review's case: an expired token, the refresh failing for now, requests turned down. Offline. */
    @Test fun aTokenThatCantBeRenewedRightNowIsOffline() = runBlocking {
        answer = { uri -> if (uri.path.endsWith("/token")) 503 to "{}" else 401 to """{"msg":"JWT expired"}""" }
        val provider = SupabaseSyncProvider(backend(expired = true), account)
        assertTrue(failure { provider.counts() } is SyncError.Offline)
        assertTrue(failure { provider.deleteAccount(DeletionTicket.make()) } is SyncError.Offline)
        assertFalse("nothing was sent with a stale token", "/functions/v1/delete-account" in paths)
    }

    /**
     * As in the app: a session left to the client's own settings (it used to renew in the background
     * and forget the session on a rate limit, so she read as signed out). The third review's finding.
     */
    private suspend fun backendLikeTheApp(expired: Boolean): SupabaseBackend {
        val backend = SupabaseBackend.inMemory(url, "sb_publishable_offline-test")
        backend.ready()
        val now = Clock.System.now()
        backend.client.auth.importSession(
            UserSession(
                accessToken = "test-access-token", refreshToken = "test-refresh-token", expiresIn = 3600, tokenType = "bearer",
                user = UserInfo(aud = "authenticated", id = account),
                expiresAt = if (expired) now - 60.seconds else now + 3600.seconds,
            ),
        )
        return backend
    }

    @Test fun aRateLimitWhileRenewingIsOffline() = runBlocking {
        answer = { uri -> if (uri.path.endsWith("/token")) 429 to """{"code":"over_request_rate_limit","msg":"Too many requests"}""" else 200 to "[]" }
        val backend = backendLikeTheApp(expired = true)
        kotlinx.coroutines.delay(300)   // time for a background renewal, if the client made one
        assertTrue(failure { SupabaseSyncProvider(backend, account).counts() } is SyncError.Offline)
        assertEquals("the session is kept", account, backend.accountId)
    }

    /**
     * A gateway's page while renewing isn't Auth's answer: offline, and the session is kept. Real ones
     * (the fourth review found the SDK reads these as an Auth error named "Unknown error").
     */
    @Test fun aGatewayPageWhileRenewingIsOffline() = runBlocking {
        val pages = listOf(
            "<html>\r\n<head><title>403 Forbidden</title></head>\r\n<body>\r\n<center><h1>403 Forbidden</h1></center>\r\n<hr><center>nginx</center>\r\n</body>\r\n</html>\r\n",
            "<!DOCTYPE html><html lang=\"en-US\"><head><title>Just a moment...</title></head><body><noscript>Enable JavaScript and cookies to continue</noscript></body></html>",
            "",
        )
        for (page in pages) {
            answer = { uri -> if (uri.path.endsWith("/token")) 403 to page else 200 to "[]" }
            val backend = backend(expired = true)
            assertTrue(page.take(30), failure { SupabaseSyncProvider(backend, account).counts() } is SyncError.Offline)
            assertEquals("the session is kept", account, backend.accountId)
        }
    }

    /** The pass's first request, the kill switch, checks her session too (the third review's finding). */
    @Test fun theConfigReadChecksHerSessionFirst() = runBlocking {
        answer = { uri -> if (uri.path.endsWith("/token")) 503 to "{}" else 200 to """[{"sync_enabled":true,"min_app_version":"1.0.0"}]""" }
        assertTrue(failure { SupabaseSyncProvider(backend(expired = true), account).config() } is SyncError.Offline)
        answer = { uri -> if (uri.path.endsWith("/token")) 400 to refreshRefused else 200 to "[]" }
        assertTrue(failure { SupabaseSyncProvider(backend(expired = true), account).config() } is SyncError.SignedOut)
    }

    @Test fun noConnectionWhileRenewingIsOffline() = runBlocking {
        val provider = SupabaseSyncProvider(backend(expired = true, url = "http://127.0.0.1:9"), account)
        assertTrue(failure { provider.counts() } is SyncError.Offline)
    }

    /** The server refusing the refresh is definitive: signed out, and the session is forgotten. */
    @Test fun aRefreshTheServerRefusesIsSignedOut() = runBlocking {
        answer = { uri -> if (uri.path.endsWith("/token")) 400 to refreshRefused else 200 to "[]" }
        val backend = backend(expired = true)
        assertTrue(failure { SupabaseSyncProvider(backend, account).counts() } is SyncError.SignedOut)
        assertNull(backend.accountId)
    }

    @Test fun noSessionIsSignedOut() = runBlocking {
        val provider = SupabaseSyncProvider(backend(session = false))
        assertTrue(failure { provider.counts() } is SyncError.SignedOut)
        assertTrue("nothing sent", paths.isEmpty())
    }

    /** A session for another account than the engine's is refused before anything is sent. */
    @Test fun aSessionForAnotherAccountIsRefused() = runBlocking {
        val provider = SupabaseSyncProvider(backend(), "0b0b0b0b-0000-4000-8000-000000000001")
        assertTrue(failure { provider.pull("check_ins", 0, 10) } is SyncError.SignedOut)
        assertTrue(paths.isEmpty())
    }

    /** A token turned down after the session was checked expired on the way: try again. */
    @Test fun aTokenTurnedDownAfterTheCheckIsOffline() = runBlocking {
        answer = { 401 to """{"code":"PGRST303","message":"JWT expired"}""" }
        val provider = SupabaseSyncProvider(backend(), account)
        assertTrue(failure { provider.counts() } is SyncError.Offline)
        assertTrue(failure { provider.deleteAccount(DeletionTicket.make()) } is SyncError.Offline)
    }

    @Test fun aServerErrorOrARateLimitIsOffline() = runBlocking {
        for (status in listOf(408, 429, 500, 503)) {
            answer = { status to "{}" }
            assertTrue("$status", failure { SupabaseSyncProvider(backend(), account).counts() } is SyncError.Offline)
        }
    }

    // Deleting her account

    /** `delete-account` answering that it deleted nothing: refused, and she's still signed in. */
    @Test fun theServerSayingNothingWasDeletedIsRefused() = runBlocking {
        answer = { 409 to """{"error":"not_deleted"}""" }
        val backend = backend()
        val refused = failure { SupabaseSyncProvider(backend, account).deleteAccount(DeletionTicket.make()) }
        assertTrue(refused is SyncError.Refused && refused.message == "not_deleted")
        assertNotNull(backend.accountId)
    }

    @Test fun deletedSignsOutHere() = runBlocking {
        answer = { uri -> if (uri.path.endsWith("/logout")) 204 to "" else 200 to """{"deleted":true}""" }
        val backend = backend()
        SupabaseSyncProvider(backend, account).deleteAccount(DeletionTicket.make())
        assertNull(backend.accountId)
        assertTrue("/functions/v1/delete-account" in paths)
    }

    /** The ticket's answer, with no session needed: gone signs out here; the rest are read as said. */
    @Test fun theTicketsAnswerIsRead() = runBlocking {
        val backend = backend()
        val provider = SupabaseSyncProvider(backend, account)
        answer = { 200 to """{"status":"not_deleted"}""" }
        assertEquals(DeletionStatus.NOT_DELETED, provider.deletionStatus(DeletionTicket.make()))
        answer = { 200 to """{"status":"unknown"}""" }
        assertEquals(DeletionStatus.UNKNOWN, provider.deletionStatus(DeletionTicket.make()))
        assertNotNull(backend.accountId)
        answer = { 503 to "{}" }
        assertTrue(failure { provider.deletionStatus(DeletionTicket.make()) } is SyncError.Offline)
        answer = { uri -> if (uri.path.endsWith("/logout")) 204 to "" else 200 to """{"status":"deleted"}""" }
        assertEquals(DeletionStatus.DELETED, provider.deletionStatus(DeletionTicket.make()))
        assertNull("the session kept here was for an account that's gone", backend.accountId)
    }

    @Test fun aTicketIsFortyThreeRandomCharacters() {
        val a = DeletionTicket.make()
        assertTrue(Regex("^[A-Za-z0-9_-]{43}$").matches(a))
        assertFalse(a == DeletionTicket.make())
    }

    // Ids

    /** A thousand ids go in requests of a hundred: one URL with them all is refused. */
    @Test fun aThousandIdsGoInRequestsOfAHundred() = runBlocking {
        answer = { 200 to "[]" }
        val provider = SupabaseSyncProvider(backend(), account)
        val ids = (0 until 1000).map { UUID.randomUUID().toString().uppercase() }
        provider.fetch("check_ins", ids)
        provider.deleteHealth("health_samples", ids)
        val rest = synchronized(seen) { seen.filter { it.path.startsWith("/rest/v1/") } }
        assertEquals(20, rest.size)
        rest.forEach { uri -> assertTrue((uri.query ?: "").split(",").count { it.length >= 36 } <= 100) }
    }

    // Her account

    @Test fun signingInHearsWhyNot() = runBlocking {
        val accounts = SupabaseAccountProvider(backend(session = false))
        answer = { 429 to """{"error_code":"over_request_rate_limit","error":"over_request_rate_limit","msg":"Too many requests"}""" }
        assertTrue("too many tries: try again later", failure { accounts.signIn("her@example.com", "pw") } is SyncError.Offline)
        answer = { 400 to """{"error_code":"invalid_credentials","error":"invalid_credentials","msg":"Invalid login credentials"}""" }
        assertTrue(failure { accounts.signIn("her@example.com", "pw") } is SyncError.Refused)
        answer = {
            422 to """{"error_code":"weak_password","error":"weak_password","msg":"Password should be at least 6 characters.","weak_password":{"reasons":["length"]}}"""
        }
        assertTrue(failure { accounts.signUp("her@example.com", "pw") } is SyncError.WeakPassword)
    }

    /** Signing out on a plane still clears the session here. */
    @Test fun signingOutWithNoConnectionStillClearsTheSession() = runBlocking {
        val backend = backend(url = "http://127.0.0.1:9")
        assertEquals(account, backend.loadedAccountId())
        SupabaseAccountProvider(backend).signOut()
        assertNull(backend.accountId)
    }

    /** The mapping, for answers the SDK passes through. */
    @Test fun theMappingOfOtherErrors() {
        assertTrue(syncError(java.io.IOException("reset")) is SyncError.Offline)
        assertTrue(syncError(IllegalStateException("odd")) is SyncError.Refused)
        assertTrue(isOffline(401) && isOffline(408) && isOffline(429) && isOffline(503))
        assertFalse(isOffline(400) || isOffline(403) || isOffline(409))
    }
}
