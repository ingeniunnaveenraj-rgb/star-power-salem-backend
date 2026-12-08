import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

val signingProperties = Properties()
val signingFile = rootProject.file("key.properties")
if (signingFile.isFile) signingFile.inputStream().use { signingProperties.load(it) }
val releaseKeys = listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
val releaseReady = releaseKeys.all { !signingProperties.getProperty(it).isNullOrBlank() } &&
    rootProject.file(signingProperties.getProperty("storeFile", "")).isFile

android {
    namespace = "com.ndstechsolution.starpowersalem"
    compileSdk = 35
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }

    defaultConfig {
        applicationId = "com.ndstechsolution.starpowersalem"
        minSdk = 26
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseReady) create("managedRelease") {
            storeFile = rootProject.file(signingProperties.getProperty("storeFile"))
            storePassword = signingProperties.getProperty("storePassword")
            keyAlias = signingProperties.getProperty("keyAlias")
            keyPassword = signingProperties.getProperty("keyPassword")
        }
    }
    buildTypes {
        getByName("release") {
            signingConfig = if (releaseReady) signingConfigs.getByName("managedRelease") else null
        }
    }
}

gradle.taskGraph.whenReady {
    if (!releaseReady && allTasks.any { it.project == project && it.name.contains("Release") }) {
        throw GradleException("Release signing is required. Follow the signing instructions in README.md.")
    }
}

flutter { source = "../.." }

dependencies {
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
}
