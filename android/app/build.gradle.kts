import java.io.FileInputStream
import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    id("kotlin-android")
    // Flutter 的 Gradle 插件必须放在 Android / Kotlin 插件之后
    id("dev.flutter.flutter-gradle-plugin")
}

// 发布签名：android/key.properties（已在 .gitignore 里，不随代码公开）
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "cn.tingshu.app"
    compileSdk = flutter.compileSdkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "cn.tingshu.app"
        // 24 = Android 7.0，覆盖到 2016 年以后绝大多数在用手机
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                storeFile = file(keystoreProperties.getProperty("storeFile"))
                storePassword = keystoreProperties.getProperty("storePassword")
                // 三种签名方案全开：
                // - v1（JAR）：个别老 ROM 的安装器/企业分发校验只认 v1
                // - v2：Android 7+ 的主力方案
                // - v3：支持密钥轮换，新系统校验更完整
                // - v4：配合 .idsig 做增量安装（应用内更新更快）
                // 只开 v2 时，少数国产安装器会报"未签名/解析失败"。
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
                enableV4Signing = true
            }
        }
    }

    buildTypes {
        release {
            // 必须用正式证书。以前缺少 key.properties 时会"退回 debug 签名"，
            // 那样的包在手机上看起来像"未签名/来源不明"，而且**无法覆盖安装**
            // （签名不同，系统会拒绝升级）。所以缺了就直接失败，别产出坏包。
            if (!hasReleaseKeystore) {
                throw GradleException(
                    "缺少 android/key.properties：release 包必须用正式证书签名。\n" +
                        "把 key.properties.example 复制成 key.properties 并填好密码与 jks 路径。"
                )
            }
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = false
            isShrinkResources = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    // 只用预编译好的 .so，不需要本机 NDK
    packaging {
        jniLibs {
            useLegacyPackaging = true
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

flutter {
    source = "../.."
}
