import java.io.FileInputStream
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = listOf(
    rootProject.file("key.properties"),
    rootProject.projectDir.parentFile.resolve("key.properties"),
).firstOrNull { it.exists() }

if (keystorePropertiesFile != null) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

// Google AdMob アプリID設定
// - debug / profile ビルド: Google 公式テスト用アプリIDを自動適用
// - release ビルド: 本番リリース前に AdMob 管理画面で発行した本番用アプリIDへ差し替えてください
val admobTestAppId = "ca-app-pub-3940256099942542~3347511713"
val admobReleaseAppId = "ca-app-pub-5267160093414926~1622799624"

android {
    namespace = "com.ishikawa_01.onedaytodo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.ishikawa_01.onedaytodo"
        minSdk = maxOf(flutter.minSdkVersion, 23)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        manifestPlaceholders["admobAppId"] = admobTestAppId
    }

    signingConfigs {
        create("release") {
            if (keystorePropertiesFile == null) {
                throw GradleException(
                    "Release signing configuration missing: key.properties was not found in android/ or project root."
                )
            }
            val requiredKeys = listOf("keyAlias", "keyPassword", "storeFile", "storePassword")
            val missingKeys = requiredKeys.filter { keystoreProperties.getProperty(it).isNullOrBlank() }
            if (missingKeys.isNotEmpty()) {
                throw GradleException(
                    "Missing required signing keys in ${keystorePropertiesFile.path}: ${missingKeys.joinToString(", ")}"
                )
            }
            val storeFilePath = keystoreProperties.getProperty("storeFile")
            val resolvedStoreFile = keystorePropertiesFile.parentFile.resolve(storeFilePath).let { candidate ->
                if (candidate.exists()) candidate else file(storeFilePath)
            }
            if (!resolvedStoreFile.exists()) {
                throw GradleException(
                    "Release keystore file not found: ${resolvedStoreFile.path}"
                )
            }
            keyAlias = keystoreProperties.getProperty("keyAlias")
            keyPassword = keystoreProperties.getProperty("keyPassword")
            storeFile = resolvedStoreFile
            storePassword = keystoreProperties.getProperty("storePassword")
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            manifestPlaceholders["admobAppId"] = admobReleaseAppId
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }
}

dependencies {
    implementation("androidx.work:work-runtime:2.10.5")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
