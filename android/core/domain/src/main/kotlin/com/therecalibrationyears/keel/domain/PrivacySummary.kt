package com.therecalibrationyears.keel.domain

/**
 * The privacy summary shown in the app (Settings > Your privacy, and About), in the layout of
 * the iOS `PrivacySummary`: last updated, "The short version", then the at-a-glance table. The
 * wording is the owner's legal text: don't reword it here beyond what [android] describes.
 */
data class PrivacySummary(
    val lastUpdated: String,
    val shortVersion: List<String>,
    /** "Your information", then the three columns. */
    val columns: List<String>,
    val atAGlance: List<Row>,
) {
    data class Row(val what: String, val kept: String, val access: String, val retention: String)

    /** One row read as a sentence with its headings (iOS `accessibilityText`). */
    fun spoken(row: Row): String =
        "${row.what}. ${columns[1]}: ${row.kept}. ${columns[2]}: ${row.access}. ${columns[3]}: ${row.retention}."

    companion object {
        const val TITLE = "Your privacy"

        /**
         * The Android wording: the owner's iOS text (5 Oct 2026) kept verbatim wherever it is
         * true of Keel on Android, with "your iPhone" as "your phone" and Apple Health as Health
         * Connect. Left out, as Android Keel doesn't have them: Apple's AI features, and device
         * backups (Google backup and device transfer exclude Keel, plan D9), so the backups
         * sentence and the "Device backups" row go. Every changed line is listed in
         * core/copy `platform-substitutions.json` for the owner's approval. The full policy is
         * the same web page as iOS ([KeelLinks.PRIVACY_POLICY]).
         */
        val android = PrivacySummary(
            lastUpdated = "Last updated: 13 December 2026",
            shortVersion = listOf(
                "Your Keel records are stored locally on your phone. Keel has no account, no cloud sync and no server holding your records. The Keel team cannot access them.",
                "You control whether to share a GP Visit Summary or export a backup.",
                "Keel currently contains no advertising, tracking or third-party analytics. Speech recognition runs on your phone without sending your recordings or records to Google, the Keel team or another service.",
                "If you email us for technical support, we receive the information you choose to include in that email.",
                "Keel supports preparation for healthcare conversations. It does not diagnose, prescribe or replace your doctor. Nothing in Keel is medical advice.",
            ),
            columns = listOf("Your information", "Where it is kept", "Access", "Retention and deletion"),
            atAGlance = listOf(
                Row(
                    "Check-ins, notes, symptoms, periods, medications and treatments",
                    "Locally on your phone",
                    "Accessible through your device; the Keel team cannot access them",
                    "Until deleted. Use Settings > Delete all my data",
                ),
                Row(
                    "Optional profile details",
                    "Locally on your phone",
                    "Accessible through your device; may be included in exports you choose",
                    "Edit your profile or use Delete all my data",
                ),
                Row(
                    "Imported Health Connect readings",
                    "Locally within Keel",
                    "Accessible through your device; the Keel team cannot access them",
                    "Remain after disconnection. Delete through Delete all my data",
                ),
                Row(
                    "Text created through voice input",
                    "Locally as part of your Keel record",
                    "Accessible through your device; the Keel team cannot access it",
                    "Delete the entry or use Delete all my data",
                ),
                Row(
                    "Exported summaries and Keel backups",
                    "Wherever you save or send them",
                    "Anyone with access to those files",
                    "Delete each copy separately. Keel cannot recall them",
                ),
                Row(
                    "Support correspondence",
                    "Our email service",
                    "Authorised Keel team members and the service provider",
                    "Up to two years, unless longer retention is legally required. Contact us to request deletion",
                ),
            ),
        )
    }
}
