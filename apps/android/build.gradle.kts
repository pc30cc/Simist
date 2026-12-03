plugins {
    alias(libs.plugins.android.application) apply false
    // Declaring KGP here also pins the Kotlin version AGP's built-in Kotlin uses (AGP 9 aligns to it).
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.kotlin.compose) apply false
    alias(libs.plugins.protobuf) apply false
}
