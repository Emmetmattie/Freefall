plugins { id("com.android.application") }

android {
    namespace = "io.github.emmetmattie.midair"
    compileSdk = 36
    defaultConfig {
        applicationId = "io.github.emmetmattie.midair"
        minSdk = 30          // the first Android that lets an accessibility service see the screen
        targetSdk = 36
        versionCode = 1
        versionName = "0.1-beta"
    }
    buildTypes {
        // The beta is signed with the build machine's throwaway key, so it carries no private key of ours.
        release { signingConfig = signingConfigs.getByName("debug"); isMinifyEnabled = false }
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    lint { abortOnError = true; checkReleaseBuilds = true }
}

dependencies { testImplementation("junit:junit:4.13.2") }
