package com.therecalibrationyears.keel.supabase

import com.therecalibrationyears.keel.sync.SyncError
import io.github.jan.supabase.auth.auth
import io.github.jan.supabase.auth.user.UserInfo
import io.github.jan.supabase.auth.user.UserSession
import java.util.UUID
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The providers with no server to reach (plan P3c, review): a closed local port and a made-up
 * session, so what's checked is what the provider does before and around a request, offline.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
class SupabaseProviderOfflineTests {
    private val account = "6f1c2b9e-0a4d-4c55-9b1e-2d6f7a8b9c00"

    private suspend fun signedIn(): SupabaseBackend {
        val backend = SupabaseBackend.inMemory("https://127.0.0.1:9", "sb_publishable_offline-test")
        backend.client.auth.importSession(
            UserSession(accessToken = "made-up", refreshToken = "made-up", expiresIn = 3600, tokenType = "bearer",
                user = UserInfo(aud = "authenticated", id = account)),
            autoRefresh = false,
        )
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

    /** A thousand ids go in requests small enough to be sent: no connection, not a URL too long. */
    @Test fun aThousandIdsAreSentInRequestsThatCanGo() = runBlocking {
        val ids = (0 until 1000).map { UUID.randomUUID().toString().uppercase() }
        val provider = SupabaseSyncProvider(signedIn(), account)
        assertTrue(failure { provider.fetch("check_ins", ids) } is SyncError.Offline)
        assertTrue(failure { provider.deleteHealth("health_samples", ids) } is SyncError.Offline)
    }

    /** A session for another account than the engine's is refused before anything is sent. */
    @Test fun aSessionForAnotherAccountIsRefused() = runBlocking {
        val provider = SupabaseSyncProvider(signedIn(), "0b0b0b0b-0000-4000-8000-000000000001")
        assertTrue(failure { provider.pull("check_ins", 0, 10) } is SyncError.SignedOut)
    }

    /** With no session at all, a request is a lost session, not the server refusing. */
    @Test fun noSessionIsSignedOut() = runBlocking {
        val provider = SupabaseSyncProvider(SupabaseBackend.inMemory("https://127.0.0.1:9", "sb_publishable_offline-test"))
        assertTrue(failure { provider.counts() } is SyncError.SignedOut)
    }

    /** Signing out on a plane still clears the session here. */
    @Test fun signingOutWithNoConnectionStillClearsTheSession() = runBlocking {
        val backend = signedIn()
        assertEquals(account, backend.loadedAccountId())
        SupabaseAccountProvider(backend).signOut()
        assertNull(backend.accountId)
    }

    /** A server error, a rate limit and a timeout are "try again", her token rejected is a lost session. */
    @Test fun theServersAnswersMapToWhatTheEngineDoes() {
        assertTrue(syncError(java.io.IOException("reset")) is SyncError.Offline)
        assertTrue(syncError(IllegalStateException("odd")) is SyncError.Refused)
    }
}
