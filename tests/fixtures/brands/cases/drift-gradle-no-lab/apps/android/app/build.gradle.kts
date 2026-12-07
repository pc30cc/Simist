// synthetic fixture for scripts/brand/validate.py --self-test (fictional values; not the app's file)
android {
    namespace = "com.example.fixture.gateway"
    defaultConfig {
        // applicationId = "com.example.fixture.old" (a comment never counts)
        applicationId = "com.example.fixture.gateway"
        versionCode = 1
    }
    flavorDimensions += "channel"
    productFlavors {
        create("development") {
            dimension = "channel"
            applicationIdSuffix = ".dev"
        }
    }
    buildTypes {
        release {
            isMinifyEnabled = true
        }
    }
}
