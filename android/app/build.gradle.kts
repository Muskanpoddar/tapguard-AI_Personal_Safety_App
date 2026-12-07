plugins {
    id("com.android.application")
    // START: FlutterFire Configuration
    id("com.google.gms.google-services")
    // END: FlutterFire Configuration
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.example.tapguard"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        // flutter_local_notifications uses Java 8 time APIs
        // (java.time.*) that aren't natively supported on
        // minSdk < 26. Core library desugaring backports them.
        // See https://developer.android.com/studio/write/java8-support.
        isCoreLibraryDesugaringEnabled = true
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.example.tapguard"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }

    // ── 16 KB page-size support ─────────────────────────────────────────
    // Android 15+ devices can use 16 KB pages, and Google Play
    // requires 16 KB support for apps targeting API 35+. Two things
    // are needed: the .so files must be stored uncompressed and
    // zip-aligned to a 16 KB boundary (AGP does this when
    // `useLegacyPackaging` is false), and each .so's ELF segments
    // must themselves be 16 KB aligned.
    packaging {
        jniLibs {
            useLegacyPackaging = false

            // We only ever use the CPU delegate — `Interpreter.fromAsset`
            // with plain `InterpreterOptions`, never `GpuDelegate`. The
            // GPU delegate's `libtensorflowlite_gpu_jni.so` ships with a
            // GNU_RELRO segment whose end is not 16 KB aligned, which
            // SIGSEGVs on a 16 KB device. Dropping it also removes
            // ~10 MB per ABI from the bundle.
            excludes += "**/libtensorflowlite_gpu_jni.so"
        }
    }
}

configurations.all {
    resolutionStrategy {
        // androidx.datastore 1.1.7 (pulled in transitively by
        // Firebase) ships a `libdatastore_shared_counter.so` whose
        // GNU_RELRO segment ends mid-page — the same 16 KB crash.
        // 1.2.1 is the first release with the segment aligned, so
        // move the whole datastore family together.
        eachDependency {
            if (requested.group == "androidx.datastore" &&
                requested.version != null
            ) {
                useVersion("1.2.1")
            }
        }
    }
}

dependencies {
    // Required by `isCoreLibraryDesugaringEnabled = true` above.
    // 2.1.x is the latest line that works with AGP 8.x.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}