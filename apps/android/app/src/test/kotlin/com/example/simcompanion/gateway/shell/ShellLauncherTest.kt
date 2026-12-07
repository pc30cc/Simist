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
 * The gateway shell's entry points in the merged manifest (D17 step U6; DEV-UI-CONTRACT section 9): MainActivity stays
 * the only LAUNCHER, so getLaunchIntentForPackage, the notification tap, DIAG-001 and every `am start` of the run
 * scripts still land on the development screens; ShellActivity (development debug builds only) is not exported, has no
 * intent filter, is portrait and lives in its own task; MainActivity carries the static shortcut that opens it, and the
 * application names its languages (android:localeConfig). Read from the manifest Robolectric runs with (the variant's
 * merged manifest, as AGP's test config names it) and through Robolectric's PackageManager.
 */
@RunWith(RobolectricTestRunner::class)
class ShellLauncherTest {
    private val app: Application get() = RuntimeEnvironment.getApplication()
    private val pm: PackageManager get() = app.packageManager
    private val shell = ShellActivity::class.java.name
    private val development get() = BuildConfig.FLAVOR == "development" && BuildConfig.DEBUG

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
    fun mainActivityIsTheLaunchIntent() {
        val launch = pm.getLaunchIntentForPackage(app.packageName)
        assertNotNull("getLaunchIntentForPackage", launch)
        assertEquals(MainActivity::class.java.name, launch!!.component?.className)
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
        val intent = developmentScreensIntent(app)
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
    }

    @Test
    fun mainActivityIsTheOnlyLauncherOfTheDevelopmentFlavor() {
        assumeTrue(development)
        assertEquals(listOf(MainActivity::class.java.name), launchers())
        val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER).setPackage(app.packageName)
        assertEquals(listOf(MainActivity::class.java.name), pm.queryIntentActivities(query, 0).map { it.activityInfo.name })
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
    fun mainActivityCarriesTheShortcutToTheShell() {
        assumeTrue(development)
        val meta = activity(MainActivity::class.java.name)!!.children("meta-data")
            .singleOrNull { it.android("name") == "android.app.shortcuts" }
        assertNotNull("android.app.shortcuts meta-data on MainActivity", meta)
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
        // A static shortcut names its target literally: it must be this build's application id and the shell.
        assertEquals(listOf(BuildConfig.APPLICATION_ID to shell), targets)
        assertNotNull(pm.resolveActivity(Intent().setClassName(BuildConfig.APPLICATION_ID, shell), 0))
    }

    @Test
    fun theApplicationNamesItsLanguages() {
        assumeTrue(development)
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
        assumeTrue(development)
        val text = app.assets.open(LICENCES_ASSET).bufferedReader().use { it.readText() }
        assertTrue(text.startsWith("THIRD-PARTY NOTICES"))
    }

    @Test
    fun otherFlavorsHaveNoShell() {
        assumeTrue(!development)
        assertNull("ShellActivity in ${BuildConfig.FLAVOR}", activity(shell))
        assertTrue(activity(MainActivity::class.java.name)!!.children("meta-data").none { it.android("name") == "android.app.shortcuts" })
        assertNull(manifest.children("application").single().android("localeConfig"))
    }

    private companion object {
        const val ANDROID = "http://schemas.android.com/apk/res/android"
        const val TEST_CONFIG = "com/android/tools/test_config.properties"
    }
}
