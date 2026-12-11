package com.example.simcompanion.gateway.shell

import android.app.Application
import android.content.ComponentName
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import com.example.simcompanion.gateway.BuildConfig
import com.example.simcompanion.gateway.MainActivity
import com.example.simcompanion.gateway.R
import com.example.simcompanion.gateway.shell.screens.LICENCES_ASSET
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.w3c.dom.Element
import org.xmlpull.v1.XmlPullParser
import java.io.File
import java.util.Properties
import javax.xml.parsers.DocumentBuilderFactory

/**
 * The gateway shell's entry points in the merged manifest (D17 step U6; DEV-UI-CONTRACT section 9). Since the owner's
 * handover (2026-12-08) the development debug variant's only LAUNCHER is the alias ShellLauncher, whose target is the
 * shell, so the app's icon, getLaunchIntentForPackage and the link notification's tap open the shell; MainActivity has
 * no intent filter there but stays exported, so every run script's explicit `am start -n …/MainActivity` still lands on
 * the development screens. ShellActivity itself is not exported, has no intent filter, is portrait and lives in its own
 * task; the alias carries the static shortcut to MainActivity, and the application names its languages
 * (android:localeConfig). In every product channel build (WS-SELFADB S6, owner D42) the shell is the app: the alias
 * (no shortcut) is the only LAUNCHER, MainActivity is not in the manifest at all, the shell has the app's own task, and
 * the link service and boot receiver are declared. The lab build keeps MainActivity as its LAUNCHER and has no shell.
 * Read from the manifest Robolectric runs with (the variant's
 * merged manifest, as AGP's test config names it) and through Robolectric's PackageManager.
 */
@RunWith(RobolectricTestRunner::class)
class ShellLauncherTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val pm: PackageManager get() = app.packageManager
    private val shell = ShellActivity::class.java.name
    private val alias = "com.example.simcompanion.gateway.shell.ShellLauncher"
    private val development get() = BuildConfig.FLAVOR == "development" && BuildConfig.DEBUG
    private val product get() = BuildConfig.PRODUCT

    /** The merged manifest of the variant under test (AGP's test_config.properties, relative to the module). */
    private val manifest: Element by lazy {
        // Robolectric's sandbox class loader does not serve it; the class path's own loader does.
        val stream = ClassLoader.getSystemClassLoader().getResourceAsStream(TEST_CONFIG)
            ?: Thread.currentThread().contextClassLoader?.getResourceAsStream(TEST_CONFIG)
        assertNotNull("$TEST_CONFIG on the class path", stream)
        val props = Properties().apply { stream!!.use { load(it) } }
        val file = File(props.getProperty("android_merged_manifest"))
        assertTrue("merged manifest at ${file.absolutePath}", file.isFile)
        DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }.newDocumentBuilder().parse(file).documentElement
    }

    private fun Element.children(tag: String): List<Element> =
        (0 until getElementsByTagName(tag).length).map { getElementsByTagName(tag).item(it) as Element }

    private fun Element.android(name: String): String? =
        getAttributeNS(ANDROID, name).takeIf { hasAttributeNS(ANDROID, name) }

    private fun activities(): List<Element> = manifest.children("activity") + manifest.children("activity-alias")

    private fun activity(name: String): Element? = activities().singleOrNull { it.android("name") == name }

    private fun launchers(): List<String> = activities().filter { a ->
        a.children("intent-filter").any { f -> f.children("category").any { it.android("name") == Intent.CATEGORY_LAUNCHER } }
    }.map { it.android("name")!! }

    @Test
    fun theLaunchIntentOpensTheShellInDevelopmentDebugAndMainActivityElsewhere() {
        val launch = pm.getLaunchIntentForPackage(app.packageName)
        assertNotNull("getLaunchIntentForPackage", launch)
        if (development || product) {
            assertTrue("the launcher alias or its target: ${launch!!.component}", launch.component?.className in setOf(alias, shell))
        } else {
            assertEquals(MainActivity::class.java.name, launch!!.component?.className)
        }
    }

    @Test
    fun theRunScriptsStillLandOnMainActivity() {
        assumeTrue("a product build has no MainActivity", !product)
        // The run scripts' launch forms: an explicit start, and one into the running activity with extras.
        for (intent in listOf(
            Intent().setClassName(app.packageName, MainActivity::class.java.name),
            Intent().setClassName(app.packageName, MainActivity::class.java.name)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP).putExtra(MainActivity.EXTRA_LINK_TEST, true),
        )) {
            assertEquals(MainActivity::class.java.name, pm.resolveActivity(intent, 0)?.activityInfo?.name)
        }
    }

    /**
     * The shell's "Open development screens" brings the running MainActivity forward instead of stacking a second one
     * on a task a run script started with `am start -n` (review R2-AND-1): the launcher intent plus REORDER_TO_FRONT,
     * no flag that clears the task or the activities above, and no extra MainActivity would act on.
     */
    @Test
    fun openDevelopmentScreensReordersTheRunningMainActivity() {
        assertNull("a product build has no development screens", developmentScreensIntent(app, product = true))
        val intent = developmentScreensIntent(app, product = false)
        assertNotNull("an intent for the development screens", intent)
        assertEquals(MainActivity::class.java.name, intent!!.component?.className)
        val flags = intent.flags
        assertTrue("REORDER_TO_FRONT", flags and Intent.FLAG_ACTIVITY_REORDER_TO_FRONT != 0)
        assertTrue("NEW_TASK (the shell has its own task)", flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        for ((name, flag) in listOf("CLEAR_TOP" to Intent.FLAG_ACTIVITY_CLEAR_TOP, "CLEAR_TASK" to Intent.FLAG_ACTIVITY_CLEAR_TASK,
                                   "SINGLE_TOP" to Intent.FLAG_ACTIVITY_SINGLE_TOP)) {
            assertFalse(name, flags and flag != 0)
        }
        assertTrue("no extras", intent.extras?.isEmpty ?: true)
        // Explicit, not the launcher intent, which opens the shell itself in development debug builds.
        assertNull("no action", intent.action)
        assertTrue("no category", intent.categories.isNullOrEmpty())
    }

    @Test
    fun theShellAliasIsTheOnlyLauncherOfTheDevelopmentDebugVariant() {
        assumeTrue(development)
        assertEquals(listOf(alias), launchers())
        val element = activity(alias)!!
        assertEquals(shell, element.android("targetActivity"))
        assertEquals("true", element.android("exported"))
        assertTrue("MainActivity keeps no intent filter", activity(MainActivity::class.java.name)!!.children("intent-filter").isEmpty())
        assertEquals("true", activity(MainActivity::class.java.name)!!.android("exported"))
        val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(app.packageName)
        assertEquals(listOf(shell), pm.queryIntentActivities(query, 0).map { it.activityInfo.targetActivity ?: it.activityInfo.name })
    }

    @Test
    fun theShellIsNotExportedAndHasItsOwnTask() {
        assumeTrue(development)
        val element = activity(shell)
        assertNotNull("ShellActivity in the merged manifest", element)
        assertEquals("false", element!!.android("exported"))
        assertTrue("no intent filter", element.children("intent-filter").isEmpty())
        val info = pm.getActivityInfo(ComponentName(app, ShellActivity::class.java), 0)
        assertFalse("exported", info.exported)
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT, info.screenOrientation)
        assertEquals("${app.packageName}.shell", info.taskAffinity)
        val main = pm.getActivityInfo(ComponentName(app, MainActivity::class.java), 0)
        assertTrue("a task of its own: ${info.taskAffinity} vs ${main.taskAffinity}", info.taskAffinity != main.taskAffinity)
        assertEquals(R.style.Theme_SimCompanion_Shell, info.themeResource)
    }

    @Test
    fun theLauncherCarriesTheShortcutToTheDevelopmentScreens() {
        assumeTrue(development)
        assertTrue(activity(MainActivity::class.java.name)!!.children("meta-data").none { it.android("name") == "android.app.shortcuts" })
        val meta = activity(alias)!!.children("meta-data")
            .singleOrNull { it.android("name") == "android.app.shortcuts" }
        assertNotNull("android.app.shortcuts meta-data on the launcher alias", meta)
        assertEquals("@xml/shell_shortcuts", meta!!.android("resource"))
        val id = app.resources.getIdentifier("shell_shortcuts", "xml", app.packageName)
        assertTrue("res/xml/shell_shortcuts", id != 0)
        val targets = mutableListOf<Pair<String?, String?>>()
        app.resources.getXml(id).use { p ->
            while (p.next() != XmlPullParser.END_DOCUMENT) {
                if (p.eventType == XmlPullParser.START_TAG && p.name == "intent") {
                    targets += p.getAttributeValue(ANDROID, "targetPackage") to p.getAttributeValue(ANDROID, "targetClass")
                }
            }
        }
        // A static shortcut names its target literally: it must be this build's application id and MainActivity.
        assertEquals(listOf(BuildConfig.APPLICATION_ID to MainActivity::class.java.name), targets)
        assertNotNull(pm.resolveActivity(Intent().setClassName(BuildConfig.APPLICATION_ID, MainActivity::class.java.name), 0))
    }

    @Test
    fun theApplicationNamesItsLanguages() {
        assumeTrue(development || product)
        val application = manifest.children("application").single()
        assertEquals("@xml/locales_config", application.android("localeConfig"))
        val locales = mutableListOf<String>()
        app.resources.getXml(R.xml.locales_config).use { p ->
            while (p.next() != XmlPullParser.END_DOCUMENT) {
                if (p.eventType == XmlPullParser.START_TAG && p.name == "locale") locales += p.getAttributeValue(ANDROID, "name")
            }
        }
        // Owner decision D34: English, Arabic (Egypt), Persian and Turkish only.
        assertEquals(listOf("en", "ar-EG", "fa", "tr"), locales)
    }

    @Test
    fun theLicencesPageHasTheNotices() {
        assumeTrue(development || product)
        val text = app.assets.open(LICENCES_ASSET).bufferedReader().use { it.readText() }
        assertTrue(text.startsWith("THIRD-PARTY NOTICES"))
    }

    @Test
    fun otherFlavorsHaveNoShell() {
        assumeTrue(!development && !product)
        assertNull("ShellActivity in ${BuildConfig.FLAVOR}", activity(shell))
        assertNull("the shell's launcher alias in ${BuildConfig.FLAVOR}", activity(alias))
        // MainActivity keeps its LAUNCHER filter (the lab flavor adds its own LabActivity entry next to it).
        assertTrue("MainActivity among ${launchers()}", MainActivity::class.java.name in launchers())
        assertTrue(activity(MainActivity::class.java.name)!!.children("meta-data").none { it.android("name") == "android.app.shortcuts" })
        assertNull(manifest.children("application").single().android("localeConfig"))
    }

    @Test
    fun theShellRunsInProductBuildsAndDevelopmentDebugOnly() {
        for (debug in listOf(true, false)) for (linkTest in listOf(true, false)) {
            for (channel in listOf("direct", "googleplay", "bazaar", "myket")) {
                assertTrue("$channel debug=$debug", shellRuns(product = true, debug = debug, flavor = channel, linkTest = linkTest))
            }
            assertFalse("lab debug=$debug", shellRuns(product = false, debug = debug, flavor = "lab", linkTest = linkTest))
        }
        assertTrue(shellRuns(product = false, debug = true, flavor = "development", linkTest = true))
        assertFalse("development release", shellRuns(product = false, debug = false, flavor = "development", linkTest = true))
        assertFalse("no link test", shellRuns(product = false, debug = true, flavor = "development", linkTest = false))
    }

    /**
     * A product build is the shell (WS-SELFADB S6): the alias is its only LAUNCHER and has no shortcut; MainActivity (the
     * development screens and their launch extras) is not declared, so no intent reaches it; the shell is not exported,
     * portrait, in the app's own task; the paired link's service and boot receiver are declared and not exported; no lab
     * screen.
     */
    @Test
    fun aProductBuildIsTheShellWithoutTheDevelopmentScreens() {
        assumeTrue(product)
        assertEquals(listOf(alias), launchers())
        val element = activity(alias)!!
        assertEquals(shell, element.android("targetActivity"))
        assertTrue(element.children("meta-data").none { it.android("name") == "android.app.shortcuts" })
        assertNull("MainActivity in ${BuildConfig.FLAVOR}", activity(MainActivity::class.java.name))
        assertNull(pm.resolveActivity(Intent().setClassName(app.packageName, MainActivity::class.java.name), 0))
        assertNull(activity("com.example.simcompanion.gateway.lab.LabActivity"))
        val info = pm.getActivityInfo(ComponentName(app, ShellActivity::class.java), 0)
        assertFalse("exported", info.exported)
        assertEquals(ActivityInfo.SCREEN_ORIENTATION_PORTRAIT, info.screenOrientation)
        assertEquals("the app's own task", app.packageName, info.taskAffinity)
        assertEquals(R.style.Theme_SimCompanion_Shell, info.themeResource)
        assertNull(developmentScreensIntent(app))
        val service = manifest.children("service").single { it.android("name") == "com.example.simcompanion.gateway.link.LinkTestService" }
        assertEquals("connectedDevice", service.android("foregroundServiceType"))
        assertEquals("false", service.android("exported"))
        val boot = manifest.children("receiver").single { it.android("name") == "com.example.simcompanion.gateway.link.BootReceiver" }
        assertEquals("false", boot.android("exported"))
    }

    private companion object {
        const val ANDROID = "http://schemas.android.com/apk/res/android"
        const val TEST_CONFIG = "com/android/tools/test_config.properties"
    }
}
