import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "app.aditok.aditok"
    // The reminder library asks for this version.
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // The daily reminder counts time with newer Java than old phones have.
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "app.aditok.aditok"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Releases are signed with the key in the file that ADITOK_SIGNING names, which is never
    // committed. Without it the debug key signs them, which is enough to run them.
    val signing = System.getenv("ADITOK_SIGNING")?.let { file ->
        Properties().apply { File(file).inputStream().use(::load) }
    }
    if (signing != null) {
        signingConfigs.create("release") {
            storeFile = File(signing.getProperty("storeFile"))
            storePassword = signing.getProperty("password")
            keyAlias = signing.getProperty("alias")
            keyPassword = signing.getProperty("password")
        }
    }

    // Speech models are stored as they are, so their size is known and copying them is quick.
    androidResources {
        noCompress += listOf("onnx", "fst", "bin", "json", "txt")
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(if (signing != null) "release" else "debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
