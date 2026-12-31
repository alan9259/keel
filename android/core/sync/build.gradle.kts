plugins {
    alias(libs.plugins.android.library)
}

// The sync seam's backend-neutral half (plan §10, P3b; port of iOS Keel/Persistence/Sync): the
// server's tables and columns, the wire format, the sync modes and the provider interface. The
// engine and the applier live in core/data, the only module that writes her records (P1g). The
// fake server and provider are in src/debug: they never reach a release build.
android {
    namespace = "com.therecalibrationyears.keel.sync"
    compileSdk = 37
    defaultConfig { minSdk = 28 }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
}

dependencies {
    implementation(libs.kotlinx.serialization.json)
    testImplementation(libs.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

// The contract tests read the shared fixtures (repo-root fixtures/sync/contract, P2).
tasks.withType<Test>().configureEach {
    inputs.dir(rootProject.layout.projectDirectory.dir("../fixtures/sync")).withPropertyName("syncFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}
