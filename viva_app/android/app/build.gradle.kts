import java.util.Properties

plugins {
    id("com.android.application")
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
    id("com.google.firebase.crashlytics")
}

// Load key.properties (local dev). CI/CD uses env vars instead.
val keyProps = Properties()
val keyPropsFile = rootProject.file("key.properties")
if (keyPropsFile.exists()) {
    keyPropsFile.inputStream().use { keyProps.load(it) }
}

fun signingPropOrNull(envVar: String, propKey: String): String? =
    System.getenv(envVar) ?: keyProps.getProperty(propKey)

val hasSigningConfig = signingPropOrNull("KEYSTORE_PATH", "storeFile") != null

android {
    namespace = "com.vivamatrimony.viva_app"
    compileSdk = 36
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    if (hasSigningConfig) {
        signingConfigs {
            create("release") {
                storeFile     = file(signingPropOrNull("KEYSTORE_PATH",     "storeFile")!!)
                storePassword = signingPropOrNull("KEYSTORE_PASSWORD", "storePassword")!!
                keyAlias      = signingPropOrNull("KEY_ALIAS",         "keyAlias")!!
                keyPassword   = signingPropOrNull("KEY_PASSWORD",      "keyPassword")!!
            }
        }
    }

    defaultConfig {
        applicationId = "com.vivamatrimony.viva_app"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            if (hasSigningConfig) {
                signingConfig = signingConfigs.getByName("release")
            }
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
        // debug uses the default debug keystore — no config needed
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
