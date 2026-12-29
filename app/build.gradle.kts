import java.io.FileInputStream
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.hilt)
    alias(libs.plugins.ksp)
    alias(libs.plugins.google.services)
    alias(libs.plugins.firebase.crashlytics)
    alias(libs.plugins.room)
    alias(libs.plugins.roborazzi)
}

// Release signing is configured via `keystore.properties` at the project root (gitignored).
// When it's absent — fresh clone, CI without secrets — release builds simply go unsigned instead
// of failing, so debug builds and the IDE keep working. See keystore.properties.template.
val keystorePropertiesFile = rootProject.file("keystore.properties")
val keystoreProperties = Properties().apply {
    if (keystorePropertiesFile.exists()) load(FileInputStream(keystorePropertiesFile))
}
val hasReleaseKeystore = keystorePropertiesFile.exists()
val billingPublicKey = keystoreProperties.getProperty("billingPublicKey", "")

android {
    namespace = "com.example.splitreader"
    compileSdk = 36

    defaultConfig {
        applicationId = "io.mirrolit.app"
        minSdk = 26
        targetSdk = 36
        versionCode = 32
        versionName = "1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"

        // Offline HQ ships a prebuilt native translator (tools/bergamot/build.sh) for these two
        // ABIs only, so 32-bit-only devices (armeabi-v7a / x86) cannot install the app at all —
        // accepted because Play has required 64-bit support since 2019. To restore them, build
        // armeabi-v7a in tools/bergamot/build.sh and add it here.
        ndk { abiFilters += listOf("arm64-v8a", "x86_64") }

        // Play Console → Monetization setup → Licensing → base64 RSA public key, supplied via
        // `billingPublicKey` in keystore.properties (gitignored). Blank in dev/CI builds:
        // PurchaseVerifier fails open (skips the check) until this is set. See P15.
        buildConfigField("String", "BILLING_PUBLIC_KEY", "\"$billingPublicKey\"")
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // Signed with the release upload key when keystore.properties is present.
            if (hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
    }
    kotlinOptions {
        jvmTarget = "11"
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    testOptions {
        unitTests {
            isIncludeAndroidResources = true
            // The full-content screenshots render whole scrollable screens: the Settings capture
            // alone is 1078x10500, and Roborazzi holds the actual, the golden and the diff at once
            // — ~135 MB of bitmap. The default test heap cannot fit that.
            all { it.maxHeapSize = "2g" }
            // Parser golden (ParserGoldenTest, golden/README.md): -Pgolden=write regenerates golden/*.json;
            // -PgoldenExtraDir=<dir> -PgoldenExtraOut=<dir> exports every book of a folder outside the repo;
            // -PgoldenExtraDir=<dir> -PgoldenExtraV32=<dir> checks its saved places against a v32 export (EarlierLayoutTest).
            all { test ->
                // The goldens and fixtures are read from disk, not the classpath: declare them so an
                // edited golden or fixture re-runs the test instead of leaving it UP-TO-DATE.
                test.inputs.files(
                    rootProject.fileTree("golden") { include("*.json", "v32/*.json") },
                    rootProject.fileTree("e2e/books") { include("*.epub", "*.fb2", "*.mobi", "*.azw3") },
                )
                    .withPathSensitivity(PathSensitivity.RELATIVE)
                    .withPropertyName("parserGoldenFiles")
                mapOf(
                    "golden" to "golden.mode",
                    "goldenExtraDir" to "golden.extraDir",
                    "goldenExtraOut" to "golden.extraOut",
                    "goldenExtraV32" to "golden.extraV32",
                ).forEach { (gradleProperty, systemProperty) ->
                    project.findProperty(gradleProperty)?.let { test.systemProperty(systemProperty, it.toString()) }
                }
                // Write mode prints the books it wrote as `fails`, so a failure caused by the harness shows.
                if (project.findProperty("golden")?.toString() == "write") test.testLogging.showStandardStreams = true
                // Corpus mode writes outside the build: track the books and always run, so a repeat writes again.
                project.findProperty("goldenExtraDir")?.let { extraDir ->
                    test.inputs.dir(file(extraDir.toString()))
                        .withPathSensitivity(PathSensitivity.RELATIVE)
                        .withPropertyName("parserGoldenExtraDir")
                    test.outputs.upToDateWhen { false }
                }
            }
        }
    }
}

room {
    schemaDirectory("$projectDir/schemas")
}

// P15: a genuine signed release must not ship with purchase-signature verification disabled.
// Gated on hasReleaseKeystore so CI / fresh clones (unsigned release, blank key) still build.
if (hasReleaseKeystore && billingPublicKey.isBlank()) {
    tasks.matching { it.name == "bundleRelease" || it.name == "assembleRelease" }.configureEach {
        doFirst {
            throw GradleException(
                "BILLING_PUBLIC_KEY is blank but a release upload keystore is present. Set " +
                    "`billingPublicKey` in keystore.properties (Play Console → Monetization setup → " +
                    "Licensing → base64 RSA public key) before building a signed release — otherwise " +
                    "P15 purchase-signature verification ships disabled (fail-open).",
            )
        }
    }
}

// Every signed bundle lands in ONE folder, named by version, whichever checkout built it (main or
// a worktree): `mirrolit.releaseDir` in local.properties (gitignored, per machine), else
// `<root>/releases` (also gitignored). bundleRelease → releases/mirrolit-<name>-<code>.aab, plus
// that version's docs/store-assets/release-notes-<name>-<code>.md beside it when it exists.
val localProperties = Properties().apply {
    val f = rootProject.file("local.properties")
    if (f.exists()) load(FileInputStream(f))
}
val releaseDir = localProperties.getProperty("mirrolit.releaseDir")?.let(::file) ?: rootProject.file("releases")
val copyReleaseBundle by tasks.registering(Copy::class) {
    val versionLabel = android.defaultConfig.let { "${it.versionName}-${it.versionCode}" }
    from(layout.buildDirectory.file("outputs/bundle/release/app-release.aab")) {
        rename { "mirrolit-$versionLabel.aab" }
    }
    from(rootProject.file("docs/store-assets/release-notes-$versionLabel.md")) {
        rename { "mirrolit-$versionLabel-release-notes.md" }
    }
    into(releaseDir)
    doLast { logger.lifecycle("Release bundle → ${releaseDir.resolve("mirrolit-$versionLabel.aab")}") }
}
tasks.matching { it.name == "bundleRelease" }.configureEach { finalizedBy(copyReleaseBundle) }

dependencies {
    implementation(libs.androidx.core.ktx)

    val composeBom = platform(libs.androidx.compose.bom)
    implementation(composeBom)
    androidTestImplementation(composeBom)
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons.extended)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.compose.ui.text.google.fonts)
    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)

    implementation(libs.androidx.activity.compose)
    implementation(libs.lifecycle.viewmodel.compose)
    implementation(libs.lifecycle.runtime.compose)
    implementation(libs.lifecycle.viewmodel)
    implementation(libs.lifecycle.runtime)

    implementation(libs.navigation.compose)

    implementation(libs.hilt.android)
    ksp(libs.hilt.compiler)
    implementation(libs.hilt.navigation.compose)

    implementation(libs.room.runtime)
    implementation(libs.room.ktx)
    ksp(libs.room.compiler)

    implementation(libs.coroutines.android)
    implementation(libs.coroutines.play.services)

    implementation(libs.mlkit.translate)
    implementation(libs.mlkit.langid)

    implementation(libs.jsoup)
    implementation(libs.gson)

    implementation(libs.retrofit)
    implementation(libs.retrofit.converter.gson)
    implementation(libs.retrofit.converter.scalars)
    implementation(libs.okhttp)
    implementation(libs.okhttp.logging)

    implementation(platform(libs.firebase.bom))
    implementation(libs.firebase.auth)
    implementation(libs.firebase.crashlytics)
    implementation(libs.androidx.credentials)
    implementation(libs.androidx.credentials.play.services.auth)
    implementation(libs.googleid)
    implementation(libs.play.services.auth)
    implementation(libs.billing.ktx)
    implementation(libs.play.app.update)

    testImplementation(libs.junit)
    testImplementation(libs.coroutines.test)
    // A real loopback server, not a mock framework: the only way to assert on the Range header we send.
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.robolectric)
    testImplementation(libs.roborazzi)
    testImplementation(libs.roborazzi.compose)
    testImplementation(libs.roborazzi.junit)
    testImplementation(libs.androidx.compose.ui.test.junit4)
    testImplementation(composeBom)
    androidTestImplementation(libs.androidx.junit)
    androidTestImplementation(libs.androidx.espresso.core)
    androidTestImplementation(libs.junit)
    androidTestImplementation(libs.coroutines.test)
    androidTestImplementation(libs.room.testing)
}

// ── QA test fixtures ──────────────────────────────────────────────────────────
// The copyright-protected real books in qa_book/ are gitignored. This task copies them
// into the androidTest assets under stable ASCII names so instrumentation tests can parse
// the actual files. Missing qa_book/ is tolerated (the dir is simply empty and the
// real-file test cases skip via Assume). Only the public-domain Gutenberg EPUB fixture
// is committed (in app/src/androidTest/assets/qa-pd/).
val qaFixtureMap = mapOf(
    "Академик Лидер.fb2" to "academic_leader.fb2",
    "Агриппа (Книга мертвых).fb2" to "agrippa.fb2",
    "1. Зов Ктулху.fb2" to "cthulhu.fb2",
    "02. Джонни Мнемоник (пер. Переводчик неизвестен) .fb2" to "johnny_mnemonic.fb2",
    "Byekker_R._Vtoroyiapokalipsis._Knyaz_Pustotyi_Kniga_Tret.fb2" to "bekker.fb2",
    "Dembski-Bouden_Aaron_[Poveliteli_nochi#1]_Lovets_dush.mobi" to "soul_hunter.mobi",
    "Kouell_Kressida_[Kak_priruchit_drakona#1]_Kak_priruchit_drakona.mobi" to "how_to_train_dragon.mobi",
)
// Staged layout: <buildDir>/generated/qaAssets/root/qa/<ascii> — the "root" dir is registered
// as an androidTest assets srcDir, so tests read the files at asset path "qa/<ascii>".
val qaStagedRoot = layout.buildDirectory.dir("generated/qaAssets/root")
val stageQaFixtures = tasks.register<Copy>("stageQaFixtures") {
    val srcDir = rootProject.layout.projectDirectory.dir("qa_book")
    into(qaStagedRoot.map { it.dir("qa") })
    qaFixtureMap.forEach { (original, ascii) ->
        from(srcDir.file(original)) { rename { ascii } }
    }
    // No-op cleanly when qa_book/ is absent (e.g. CI without the local books).
    onlyIf { srcDir.asFile.exists() }
}

android.sourceSets.getByName("androidTest").assets.srcDir(qaStagedRoot)
// Exported Room schemas staged as androidTest assets for future MigrationTestHelper-based tests.
android.sourceSets.getByName("androidTest").assets.srcDir("$projectDir/schemas")
// Stage fixtures before any androidTest asset-merge/packaging task consumes the srcDir.
tasks.matching { it.name.contains("AndroidTest") && it.name.contains("Assets") }
    .configureEach { dependsOn(stageQaFixtures) }
