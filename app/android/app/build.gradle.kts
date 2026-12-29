import java.util.Base64
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// The publisher supplies this configuration once; recipients only install
// the APK. Unconfigured development builds keep the background fallback.
if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

val loopchatSigning = Properties().apply {
    val config = rootProject.file("key.properties")
    if (config.exists()) config.inputStream().use { load(it) }
}

android {
    // Mirror Flutter's pinned relay in the native background listener.
    val relayUrl = providers.gradleProperty("dart-defines").orNull.orEmpty().split(",")
        .map { String(Base64.getDecoder().decode(it), Charsets.UTF_8) }
        .firstOrNull { it.startsWith("LOOPCHAT_RELAY_URL=") }
        ?.substringAfter("=")?.trimEnd('/').orEmpty()
    require(relayUrl.isEmpty() || Regex("""wss://[a-zA-Z0-9.-]+(:[0-9]{1,5})?""").matches(relayUrl))
    buildFeatures { buildConfig = true }
    defaultConfig { buildConfigField("String", "RELAY_URL", "\"$relayUrl\"") }

    namespace = "dev.loopchat.loopchat"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.loopchat.loopchat"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (loopchatSigning.isNotEmpty()) {
            create("loopchatRelease") {
                storeFile = file(loopchatSigning.getProperty("storeFile"))
                storePassword = loopchatSigning.getProperty("storePassword")
                keyAlias = loopchatSigning.getProperty("keyAlias")
                keyPassword = loopchatSigning.getProperty("keyPassword")
            }
        }
    }
    buildTypes {
        release {
            signingConfig = if (loopchatSigning.isNotEmpty()) signingConfigs.getByName("loopchatRelease") else null
        }
    }
    packaging {
        jniLibs {
            // Lossless APK compression; Android extracts identical libraries
            // at install time. Keep all codecs, crypto and Bluetooth features.
            useLegacyPackaging = true
        }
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

dependencies {
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation(platform("com.google.firebase:firebase-bom:35.0.0"))
    implementation("com.google.firebase:firebase-messaging")
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}
