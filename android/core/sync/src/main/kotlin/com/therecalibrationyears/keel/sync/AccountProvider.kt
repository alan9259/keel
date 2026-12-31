package com.therecalibrationyears.keel.sync

/**
 * Her account on the backend (plan §10, P3c; iOS `AccountProvider`): signing in, signing up, a
 * password reset, and signing out. The engine only ever sees the account id this gives it; the
 * Supabase one is in :core:supabase.
 */
interface AccountProvider {
    /** Her account id while she's signed in (lower case, as the server writes `owner_id`). */
    val accountId: String?

    /** Signs in with her email and password. Returns her account id. */
    suspend fun signIn(email: String, password: String): String

    /**
     * Makes her account. With "Confirm email" on (D3) she signs in once she has opened the link the
     * server emails her; until then the result is [SignUpResult.ConfirmEmail].
     */
    suspend fun signUp(email: String, password: String): SignUpResult

    /** Emails her a link to choose a new password. */
    suspend fun resetPassword(email: String)

    /** Signs out here; her account and its data stay on the server. */
    suspend fun signOut()
}

sealed class SignUpResult {
    data class SignedIn(val account: String) : SignUpResult()
    /** She confirms her address first: the server has emailed her a link. */
    object ConfirmEmail : SignUpResult()
}
