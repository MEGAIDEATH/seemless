plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.VERSION_17
    targetCompatibility = JavaVersion.VERSION_17
}

kotlin {
    compilerOptions {
        jvmTarget.set(org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17)
    }
}

dependencies {

    testImplementation(libs.junit)
}

tasks.test {
    testLogging {
        events("passed", "failed", "skipped")
        showStandardStreams = true
        exceptionFormat = org.gradle.api.tasks.testing.logging.TestExceptionFormat.FULL
    }
}

// ./gradlew :loopengine:generateFixtures -PfixtureDir=<dir>
tasks.register<JavaExec>("generateFixtures") {
    classpath = sourceSets["test"].runtimeClasspath
    mainClass.set("com.seemless.loopengine.FixtureGeneratorKt")
    args(project.findProperty("fixtureDir")?.toString() ?: "${rootDir}/app/src/androidTest/fixtures")
}
