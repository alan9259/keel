import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// The Play upload key never lives in this repo. Its details are read from a properties file
// outside it (KEEL_UPLOAD_PROPERTIES, default ~/.keel/upload.properties) with storeFile,
// storePassword, keyAlias and keyPassword. Without it, release builds are debug-signed for
// testing on a phone or emulator, and the Play bundle (bundleRelease) refuses to build.
val uploadPropertiesFile = file(System.getenv("KEEL_UPLOAD_PROPERTIES") ?: "${System.getProperty("user.home")}/.keel/upload.properties")
val uploadProperties: Properties? = uploadPropertiesFile.takeIf { it.isFile }?.let { f -> Properties().apply { f.inputStream().use(::load) } }
if (uploadProperties == null && gradle.startParameter.taskNames.any { it.contains("bundleRelease", ignoreCase = true) }) {
    throw GradleException("bundleRelease needs the Play upload key: put its details in $uploadPropertiesFile (see android/CLAUDE.md).")
}

android {
    namespace = "com.therecalibrationyears.keel"
    compileSdk = 37

    defaultConfig {
        // Immutable once uploaded to Play; confirm with the owner before the first upload.
        applicationId = "com.therecalibrationyears.keel"
        minSdk = 28
        targetSdk = 36
        versionCode = 8
        versionName = "1.1.0"
    }

    signingConfigs {
        uploadProperties?.let { p ->
            create("upload") {
                storeFile = file(p.getProperty("storeFile"))
                storePassword = p.getProperty("storePassword")
                keyAlias = p.getProperty("keyAlias")
                keyPassword = p.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
            // Signed with the upload key when it's set up (Play App Signing then signs for
            // phones); otherwise debug-signed, for testing only.
            signingConfig = signingConfigs.findByName("upload") ?: signingConfigs.getByName("debug")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true }
    testOptions { unitTests { isIncludeAndroidResources = true } }
}

dependencies {
    implementation(project(":core:domain"))
    implementation(project(":core:copy"))
    implementation(project(":core:designsystem"))
    implementation(project(":core:data"))
    implementation(project(":core:platform"))
    implementation(libs.biometric) // FragmentActivity, for the biometric prompt
    implementation(project(":feature:onboarding"))
    implementation(project(":feature:home"))
    implementation(project(":feature:checkin"))
    implementation(project(":feature:medications"))
    implementation(project(":feature:cycle"))
    implementation(project(":feature:insights"))
    implementation(project(":feature:gpsummary"))
    implementation(project(":feature:settings"))
    // The Supabase providers, and with them INTERNET: debug builds only (back up to the dev project),
    // internal builds at P5. Release builds have neither (plan §10, P3c).
    debugImplementation(project(":core:supabase"))
    implementation(libs.navigation3.runtime)
    implementation(libs.navigation3.ui)
    implementation(libs.kotlinx.serialization.json)
    implementation(libs.androidx.core.splashscreen)
    implementation(libs.kotlinx.coroutines.android)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.process) // foreground: auto-log and reminder top-up
    implementation(libs.work.runtime) // the daily reminder top-up (D11)
    implementation(platform(libs.compose.bom))
    implementation(libs.compose.ui.tooling.preview)
    debugImplementation(libs.compose.ui.tooling)
    testImplementation(libs.junit)
    testImplementation(libs.robolectric)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.work.testing)
}

// `-Pkeel.syncFake=true` runs the app's tests again with every launch signed in to the fake sync
// server (plan P3b, §13.1: L1 twice; iOS `KEEL_SYNC_FAKE`).
tasks.withType<Test>().configureEach {
    systemProperty("keel.syncFake", providers.gradleProperty("keel.syncFake").getOrElse("false"))
}
