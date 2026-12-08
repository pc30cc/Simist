package com.example.simcompanion.selfadb.helper

/**
 * Builds the one `exec:` command that starts the product helper as the shell uid, over the app's own paired adb
 * connection (WS-SELFADB S3). The command is the only thing the app ever asks adbd to run, and every part of it is
 * either a constant or validated here, so nothing from outside the app can reach the device shell through it:
 *
 *   export CLASSPATH='<apk>'; exec app_process / --nice-name=<name> <class> <version> 2>/dev/null
 *
 * - `<apk>` is the app's own installed `base.apk` (PackageManager's `sourceDir`), checked against the shapes Android
 *   gives it (internal `/data/app/…` or adopted storage `/mnt/expand/<uuid>/app/…`) with a closed character set and
 *   no `..`; it is single-quoted as well, though the character set already excludes every shell metacharacter.
 * - `exec` makes the helper adbd's direct child, so when the stream closes its stdin ends and it exits (no orphan).
 * - stderr goes to /dev/null: on a raw `exec:` stream adbd merges stderr into stdout, and any stray runtime warning
 *   would corrupt the frame stream. The helper logs to logcat instead.
 */
object HelperLaunch {
    const val MAIN_CLASS = "com.example.simcompanion.prodhelper.ProductHelperMain"
    /** What `ps` shows instead of `app_process`; never a name that hides what it is. */
    const val NICE_NAME = "simcompanion-callaudio"

    private val SEGMENT = Regex("[A-Za-z0-9._~=+-]+")
    private val UUID_DIR = Regex("[0-9a-fA-F-]{8,64}")
    private val CLASS = Regex("[A-Za-z_][A-Za-z0-9_]*(\\.[A-Za-z_][A-Za-z0-9_]*)+")
    private val NICE = Regex("[a-z0-9][a-z0-9._-]{0,47}")

    fun command(apkPath: String, version: Int = HelperWire.PROTOCOL_VERSION, mainClass: String = MAIN_CLASS, niceName: String = NICE_NAME): String {
        checkApkPath(apkPath)
        require(CLASS.matches(mainClass)) { "main class" }
        require(NICE.matches(niceName)) { "nice name" }
        require(version in 1..65535) { "version" }
        return "export CLASSPATH='$apkPath'; exec app_process / --nice-name=$niceName $mainClass $version 2>/dev/null"
    }

    /** Throws [IllegalArgumentException] unless [path] is an installed APK path of the expected shape. */
    fun checkApkPath(path: String) {
        require(path.length in 1..512) { "apk path length" }
        require(path.endsWith("/base.apk")) { "apk path must be the installed base.apk" }
        val rest = when {
            path.startsWith("/data/app/") -> path.removePrefix("/data/app/")
            path.startsWith("/mnt/expand/") -> {
                val afterExpand = path.removePrefix("/mnt/expand/")
                val uuid = afterExpand.substringBefore('/')
                require(UUID_DIR.matches(uuid)) { "adopted-storage volume" }
                val tail = afterExpand.removePrefix("$uuid/")
                require(tail.startsWith("app/")) { "adopted-storage app dir" }
                tail.removePrefix("app/")
            }
            else -> throw IllegalArgumentException("apk path outside the app install dirs")
        }
        val segments = rest.split('/')
        require(segments.size in 2..4) { "apk path depth" }
        for (s in segments) {
            require(SEGMENT.matches(s)) { "apk path segment" }
            require(s != "." && s != "..") { "apk path segment" }
        }
    }

    /**
     * Parses the helper's arguments (`<version>`) on the helper side; returns the version or null when the app and
     * the helper code inside the same APK disagree (cannot happen with one APK; checked so a mismatch fails loudly).
     */
    fun parseArgs(args: Array<String>): Int? {
        if (args.size != 1) return null
        val v = args[0].toIntOrNull() ?: return null
        return if (v == HelperWire.PROTOCOL_VERSION) v else null
    }
}
