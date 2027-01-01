plugins {
    alias(libs.plugins.android.library)
}

// Supabase, and only here (plan §10, P3c; D7: the official SDK): the sync and account providers over
// the Data API, Auth and the delete-account and deletion-status functions. Debug builds depend on it
// (internal builds at P5), so a release build has none of it and no INTERNET; nothing else in the app
// sees the SDK, only core/sync's SyncProvider and AccountProvider.
android {
    namespace = "com.therecalibrationyears.keel.supabase"
    compileSdk = 37
    defaultConfig { minSdk = 28 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    testOptions { unitTests { isIncludeAndroidResources = true } }
}

dependencies {
    api(project(":core:sync"))
    implementation(platform(libs.supabase.bom))
    implementation(libs.supabase.postgrest)
    implementation(libs.supabase.auth)
    implementation(libs.supabase.functions)
    implementation(libs.ktor.client.okhttp)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.kotlinx.coroutines.android)
    // The scenarios against the dev project run the real engine on Room (plan P3c, gate).
    testImplementation(project(":core:data"))
    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.kotlinx.coroutines.test)
}

// `-Pkeel.devAccounts=<file>` (tools/sync/dev_integration.sh) runs the scenarios against dev; without
// it they're skipped, so the normal suite stays offline.
tasks.withType<Test>().configureEach {
    systemProperty("keel.devAccounts", providers.gradleProperty("keel.devAccounts").getOrElse(""))
}
