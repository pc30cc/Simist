# WS-SELFADB S5: R8 rules the app inherits when it packs :callaudio (product channels with the self-ADB route).

# app_process starts the product helper by class name off the installed APK (HelperLaunch.MAIN_CLASS), as the shell
# uid; nothing in the app calls it, so R8 must keep its name and its main method.
-keep class com.example.simcompanion.prodhelper.ProductHelperMain {
    public static void main(java.lang.String[]);
}

# EdDSA-Java (:selfadb's Edwards25519 arithmetic) ships EdDSAEngine/EdDSAPrivateKey helpers that refer to the JDK's
# sun.security.x509, absent on Android. :selfadb uses only the math/spec classes, never those paths.
-dontwarn sun.security.x509.**
