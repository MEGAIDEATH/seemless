import org.jetbrains.compose.desktop.application.dsl.TargetFormat

plugins {
    alias(libs.plugins.kotlin.jvm)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.jetbrains.compose)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions { jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17) }
}

/** FFmpeg natives only for the OS being packaged (an installer for one OS never carries the other's). */
val osClassifier: String = when {
    org.gradle.internal.os.OperatingSystem.current().isWindows -> "windows-x86_64"
    org.gradle.internal.os.OperatingSystem.current().isMacOsX -> "macosx-x86_64"
    else -> "linux-x86_64"
}

dependencies {
    implementation(project(":core"))
    implementation(compose.desktop.currentOs)
    implementation(compose.material3)
    implementation(compose.materialIconsExtended)
    implementation(libs.kotlinx.coroutines.swing)
    implementation(libs.sqlite.jdbc)
    // MPRIS on Linux (D-Bus; MIT licence); unused on Windows
    implementation("com.github.hypfvieh:dbus-java-core:5.2.2")
    implementation("com.github.hypfvieh:dbus-java-transport-native-unixsocket:5.2.2")
    implementation("org.slf4j:slf4j-nop:2.0.17")
    // global media keys on Windows (Apache 2.0)
    implementation("net.java.dev.jna:jna-platform:5.15.0")
    // FFmpeg (LGPL build of the JavaCPP presets; no -gpl artifacts) for every format Seemless does not decode itself
    implementation(libs.bytedeco.ffmpeg)
    implementation("org.bytedeco:ffmpeg:${libs.versions.bytedecoFfmpeg.get()}:$osClassifier")
    implementation(libs.bytedeco.javacpp)
    implementation("org.bytedeco:javacpp:${libs.versions.javacpp.get()}:$osClassifier")
    testImplementation(libs.junit)
}

tasks.test {
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

val appVersion = "1.2.0"

compose.desktop {
    application {
        mainClass = "com.seemless.desktop.MainKt"
        jvmArgs += listOf("-Xmx1g", "-Dsun.java2d.uiScale.enabled=true")
        nativeDistributions {
            targetFormats(TargetFormat.Msi, TargetFormat.AppImage, TargetFormat.Deb)
            packageName = "Seemless"
            packageVersion = appVersion
            description = "Music player that repeats whole songs seamlessly"
            vendor = "Seemless"
            copyright = "Seemless contributors"
            licenseFile.set(rootProject.file("LICENSE-THIRD-PARTY.txt"))
            modules("java.sql", "java.naming", "jdk.unsupported", "jdk.httpserver", "java.net.http", "jdk.crypto.ec", "java.desktop", "java.management", "java.prefs",
                "jdk.security.auth", "java.xml", "jdk.net")
            windows {
                iconFile.set(project.file("packaging/seemless.ico"))
                menu = true
                menuGroup = "Seemless"
                shortcut = true
                perUserInstall = true
                dirChooser = true
                upgradeUuid = "8a1c3c55-6f0c-4a49-9d7e-3d3f3a5c9b11"
            }
            linux {
                iconFile.set(project.file("packaging/seemless.png"))
                packageName = "seemless"
                appCategory = "AudioVideo"
                menuGroup = "AudioVideo;Audio;Player"
            }
        }
    }
}
