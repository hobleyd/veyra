plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.plugin.compose")
    id("org.jetbrains.kotlin.plugin.serialization")
}

// The iPhone app's version, so the two go together.
val marketingVersion = Regex("MARKETING_VERSION: \"([^\"]+)\"")
    .find(rootProject.file("../project.yml").readText())!!.groupValues[1]

android {
    namespace = "au.com.sharpblue.veyra.tv"
    compileSdk { version = release(37) { minorApiLevel = 2 } }

    defaultConfig {
        applicationId = "au.com.sharpblue.veyra.tv"
        minSdk = 26
        targetSdk = 36
        versionName = marketingVersion
        versionCode = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt()
        // Most Chromecasts with Google TV run 32-bit apps only.
        ndk { abiFilters += listOf("arm64-v8a", "armeabi-v7a") }
    }

    buildTypes {
        release {
            // Installed with adb, not from a store, so this computer's debug
            // key will do. An update has to be signed with the same key.
            signingConfig = signingConfigs.getByName("debug")
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures { compose = true; buildConfig = true }

    // Measuring the sound for the slideshow.
    sourceSets["main"].kotlin.directories.add(rootProject.file("../prism/kotlin").path)
    // The slideshow page is the Chromecast's (docs/cast and prism), plus tv.html.
    sourceSets["main"].assets.directories.add(layout.buildDirectory.dir("slideshow").get().asFile.path)

    testOptions.unitTests {
        isIncludeAndroidResources = true
        all {
            it.systemProperty("java.library.path", layout.buildDirectory.dir("engine/host").get().asFile.path)
            it.systemProperty("robolectric.graphicsMode", "NATIVE")
            it.systemProperty("veyra.screenshots", layout.buildDirectory.dir("screenshots").get().asFile.path)
            it.systemProperty("veyra.repo", rootProject.file("..").path)
            it.maxHeapSize = "3g"
        }
    }
}

// The engine, for the TV and for this computer (the tests run the real one).
fun engineTask(name: String, out: Provider<String>, vararg abis: String) = tasks.register<Exec>(name) {
    inputs.files(fileTree(rootProject.file("../core/src")), rootProject.file("../core/Cargo.toml"),
                 fileTree(rootProject.file("../prism/rust")) { exclude("target") },
                 fileTree(rootProject.file("engine/src")), rootProject.file("engine/Cargo.toml"),
                 rootProject.file("../scripts/build-android-engine.sh"))
    abis.forEach { outputs.dir("${out.get()}/$it") }
    environment("ANDROID_HOME", androidComponents.sdkComponents.sdkDirectory.get().asFile.path)
    commandLine(listOf(rootProject.file("../scripts/build-android-engine.sh").path, out.get()) + abis)
}
val engineForTV = engineTask("engineForTV", provider { file("src/main/jniLibs").path }, "arm64-v8a", "armeabi-v7a")
val engineForTests = engineTask("engineForTests", layout.buildDirectory.dir("engine").map { it.asFile.path }, "host")
val slideshowPage = tasks.register<Sync>("slideshowPage") {
    from(rootProject.file("../docs/cast")) { include("stage.js", "stage.css") }
    from(rootProject.file("../prism/web")) { include("prism.js") }
    into(layout.buildDirectory.dir("slideshow/slideshow"))
}
tasks.named("preBuild") { dependsOn(slideshowPage) }
tasks.configureEach {
    if (name.startsWith("merge") && name.endsWith("JniLibFolders")) dependsOn(engineForTV)
    if (name.startsWith("test") && name.endsWith("UnitTest")) dependsOn(engineForTests)
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2026.12.00"))
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material:material-icons-extended")
    implementation("androidx.tv:tv-material:1.1.0")
    implementation("androidx.activity:activity-compose:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.11.1")
    implementation("androidx.media3:media3-exoplayer:1.11.2")
    implementation("androidx.media3:media3-session:1.11.2")
    implementation("androidx.webkit:webkit:1.18.0")
    implementation("io.coil-kt.coil3:coil-compose:3.7.0")
    implementation("io.coil-kt.coil3:coil-network-okhttp:3.7.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.13.0")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.11.0")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.robolectric:robolectric:4.18.1")
    testImplementation("androidx.compose.ui:ui-test-junit4")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
    debugImplementation("androidx.compose.ui:ui-test-manifest")
}
