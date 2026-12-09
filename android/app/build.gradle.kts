import org.gradle.api.GradleException
import java.io.FileInputStream
import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

data class FixedSigningInfo(
    val storeFilePath: String,
    val storePassword: String,
    val keyAlias: String,
    val keyPassword: String,
)

fun resolveFixedSigning(): FixedSigningInfo? {
    val envStore = System.getenv("READER_KEYSTORE_PATH")
    val envStorePass = System.getenv("READER_KEYSTORE_PASSWORD")
    val envAlias = System.getenv("READER_KEY_ALIAS")
    val envKeyPass = System.getenv("READER_KEY_PASSWORD")
    if (!envStore.isNullOrBlank() && !envStorePass.isNullOrBlank() && !envAlias.isNullOrBlank() && !envKeyPass.isNullOrBlank()) {
        return FixedSigningInfo(envStore, envStorePass, envAlias, envKeyPass)
    }

    val propsFile = rootProject.file("keystore.properties")
    if (propsFile.exists()) {
        val props = Properties().apply {
            FileInputStream(propsFile).use { load(it) }
        }
        val storeFile = props.getProperty("storeFile")?.trim().orEmpty()
        val storePass = props.getProperty("storePassword")?.trim().orEmpty()
        val alias = props.getProperty("keyAlias")?.trim().orEmpty()
        val keyPass = props.getProperty("keyPassword")?.trim().orEmpty()
        if (storeFile.isNotEmpty() && storePass.isNotEmpty() && alias.isNotEmpty() && keyPass.isNotEmpty()) {
            return FixedSigningInfo(storeFile, storePass, alias, keyPass)
        }
    }
    return null
}

val fixedSigning = resolveFixedSigning()
val allowEphemeralDebugKey =
    (project.findProperty("allowEphemeralDebugKey") as String?)?.toBoolean() == true

android {
    namespace = "com.eidnoat.reader"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.eidnoat.reader"
        minSdk = 26
        targetSdk = 35
        versionCode = (project.findProperty("readerVersionCode") as String?)?.toIntOrNull() ?: 1
        versionName = (project.findProperty("readerVersionName") as String?) ?: "0.5.2-dev"

        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    signingConfigs {
        if (fixedSigning != null) {
            create("fixed") {
                storeFile = file(fixedSigning.storeFilePath)
                storePassword = fixedSigning.storePassword
                keyAlias = fixedSigning.keyAlias
                keyPassword = fixedSigning.keyPassword
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        debug {
            if (fixedSigning != null) {
                signingConfig = signingConfigs.getByName("fixed")
            } else if (!allowEphemeralDebugKey) {
                throw GradleException(
                    "Fixed signing config missing! Run `./scripts/init-keystore.sh` or pass `-PallowEphemeralDebugKey=true` for ephemeral debug builds.",
                )
            }
        }
        release {
            if (fixedSigning != null) {
                signingConfig = signingConfigs.getByName("fixed")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    val splitApks = (project.findProperty("splitApks") as String?)?.toBoolean() == true
    if (splitApks) {
        splits {
            abi {
                isEnable = true
                reset()
                include("arm64-v8a", "armeabi-v7a", "x86_64")
                isUniversalApk = true
            }
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = "17"
    }

    buildFeatures {
        compose = true
        buildConfig = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
        jniLibs {
            useLegacyPackaging = false
        }
    }

    lint {
        abortOnError = true
        warningsAsErrors = false
        checkReleaseBuilds = false
        ignoreTestSources = true
        checkDependencies = false
    }
}

dependencies {
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.core.splashscreen)

    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    implementation(libs.androidx.compose.material.icons)
    implementation(libs.androidx.compose.material3.adaptive.nav.suite)
    implementation(libs.androidx.compose.material3.adaptive)
    implementation(libs.androidx.compose.material3.adaptive.layout)

    implementation(libs.androidx.navigation.compose)
    implementation(libs.androidx.window)
    implementation(libs.androidx.webkit)
    implementation(libs.androidx.media3.exoplayer)
    implementation(libs.androidx.media3.session)
    implementation(libs.coil.compose)
    implementation(libs.kotlinx.coroutines.android)

    // Required by UniFFI Kotlin bindings on Android
    implementation(variantOf(libs.jna) { artifactType("aar") })

    debugImplementation(libs.androidx.compose.ui.tooling)
    testImplementation(libs.junit)
    // Real org.json for JVM unit tests; the android.jar stub throws "Stub!".
    testImplementation(libs.json)
}
