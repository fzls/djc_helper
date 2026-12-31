import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// release 签名配置：优先环境变量（CI 用 GitHub Actions secrets），其次 android/key.properties（本地，gitignored）
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

fun releaseSigningValue(envName: String, propName: String): String? {
    val fromEnv = System.getenv(envName)
    if (!fromEnv.isNullOrBlank()) return fromEnv
    val fromProp = keystoreProperties.getProperty(propName)
    return if (fromProp.isNullOrBlank()) null else fromProp
}

val releaseStorePath = releaseSigningValue("ANDROID_KEYSTORE_PATH", "storeFile")
val releaseStorePassword = releaseSigningValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = releaseSigningValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = releaseSigningValue("ANDROID_KEY_PASSWORD", "keyPassword")
val hasReleaseSigning = listOf(releaseStorePath, releaseStorePassword, releaseKeyAlias, releaseKeyPassword).all { !it.isNullOrBlank() }

android {
    namespace = "com.djchelper.djc_helper_mobile"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.djchelper.djc_helper_mobile"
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
        // 所有构建类型（含 debug）默认占位符，避免 manifest merger 因占位符未定义失败；
        // release 可在 DJC_RELEASE_DEBUGGABLE=1 时覆盖为 true 用于本地真机排障。
        manifestPlaceholders["djcManifestDebuggable"] = "false"
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = rootProject.file(releaseStorePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        debug {
            // debug 构建保持 android:debuggable=true（不被 defaultConfig 的占位默认值覆盖）
            manifestPlaceholders["djcManifestDebuggable"] = "true"
            // 本地真机调试时可用 --debug-release-sign 让 debug 包复用 release 签名，
            // 从而覆盖安装保留数据 + 仍可 run-as / 推送 pending_tasks.json 做调试。
            if (System.getenv("DJC_DEBUG_USE_RELEASE_SIGNING") == "1" && hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
        release {
            // 仅用于排查 release 专属问题：DJC_RELEASE_DEBUGGABLE=1 时仅在合并清单写入 android:debuggable=true，
            // 不改变 isDebuggable（避免 Flutter buildModeFor 切到 JIT debug）。正式打包/CI 不设置该变量。
            manifestPlaceholders["djcManifestDebuggable"] = (System.getenv("DJC_RELEASE_DEBUGGABLE") == "1").toString()
            // 已配置 release keystore 时使用正式签名；未配置时回退 debug 签名，仅便于本地调试（正式发布会被构建脚本拦截）
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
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
    // 1.17.0+ 才提供 NotificationCompat 的实时通知 API（setRequestPromotedOngoing / setShortCriticalText / ProgressStyle）
    implementation("androidx.core:core-ktx:1.17.0")
}
