package com.example.simcompanion.gateway.shell.model

import android.Manifest
import com.example.simcompanion.gateway.shell.model.PermissionChecklist.Item
import com.example.simcompanion.gateway.shell.model.PermissionChecklist.RowState
import com.example.simcompanion.gateway.shell.model.PermissionChecklist.Step
import com.example.simcompanion.gateway.telephony.common.TelephonyPermission
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * The shell's permission rows (D17 preview, D21): only Nearby devices is required; notifications and every phone and
 * messages item are optional; a permanent denial is never requested again. JVM only.
 */
class PermissionChecklistTest {
    private fun facts(
        granted: Set<String> = emptySet(),
        refused: Set<String> = emptySet(),
        rationale: Set<String> = emptySet(),
    ) = PermissionChecklist.Facts({ it in granted }, { it in refused }, { it in rationale })

    private val bluetooth = setOf(Manifest.permission.BLUETOOTH_ADVERTISE, Manifest.permission.BLUETOOTH_CONNECT)

    @Test fun onlyNearbyDevicesIsRequired() {
        assertEquals(listOf(Item.NEARBY), Item.entries.filter { it.required })
        assertEquals(bluetooth, Item.NEARBY.permissions.toSet())
        assertFalse(Item.NOTIFICATIONS.required)
        assertEquals(listOf(Manifest.permission.POST_NOTIFICATIONS), Item.NOTIFICATIONS.permissions)
        assertTrue(PermissionChecklist.items(Step.ACCESS).none { it.required })
    }

    @Test fun theNearbyStepNeedsBothBluetoothPermissionsAndNothingElse() {
        assertFalse(PermissionChecklist.requiredGranted(Step.NEARBY) { false })
        assertFalse(PermissionChecklist.requiredGranted(Step.NEARBY) { it == Manifest.permission.BLUETOOTH_CONNECT })
        assertTrue("notifications denied is fine", PermissionChecklist.requiredGranted(Step.NEARBY) { it in bluetooth })
        assertTrue("the access step has nothing required", PermissionChecklist.requiredGranted(Step.ACCESS) { false })
    }

    @Test fun stepsGroupTheirItems() {
        assertEquals(listOf(Item.NEARBY, Item.NOTIFICATIONS), PermissionChecklist.items(Step.NEARBY))
        assertEquals(listOf(Item.MESSAGES, Item.SEND_TEXTS, Item.CALL_HISTORY, Item.CONTACTS, Item.PLACE_CALLS),
            PermissionChecklist.items(Step.ACCESS))
    }

    @Test fun aRowIsGrantedAskOrOpenSettings() {
        assertEquals(RowState.ASK, PermissionChecklist.state(Item.MESSAGES, facts()))
        assertEquals(RowState.GRANTED, PermissionChecklist.state(Item.MESSAGES,
            facts(granted = setOf(Manifest.permission.READ_SMS, Manifest.permission.RECEIVE_SMS))))
        assertEquals("half granted still asks", RowState.ASK, PermissionChecklist.state(Item.MESSAGES,
            facts(granted = setOf(Manifest.permission.READ_SMS))))
        assertEquals("denied once, rationale offered: ask again", RowState.ASK, PermissionChecklist.state(Item.CONTACTS,
            facts(refused = setOf(Manifest.permission.READ_CONTACTS), rationale = setOf(Manifest.permission.READ_CONTACTS))))
        assertEquals("denied for good", RowState.OPEN_SETTINGS, PermissionChecklist.state(Item.CONTACTS,
            facts(refused = setOf(Manifest.permission.READ_CONTACTS))))
    }

    /** Review A3: asking marks nothing; only an answer that refused a permission twice, or after a rationale, does. */
    @Test fun onlyARepeatedRefusalIsForGood() {
        val contacts = Manifest.permission.READ_CONTACTS
        val sms = Manifest.permission.READ_SMS
        val none = PermissionChecklist.Refusals()
        val noRationale: (String) -> Boolean = { false }

        // Back closes the question: denied, no rationale before or after. Not for good; the row still asks.
        val back = PermissionChecklist.afterAnswer(none, mapOf(contacts to false), emptySet(), noRationale)
        assertEquals(PermissionChecklist.Refusals(once = setOf(contacts)), back)
        assertEquals(RowState.ASK, PermissionChecklist.state(Item.CONTACTS, facts(refused = back.forGood)))

        // A first "Don't allow": Android offers a rationale afterwards, so it may ask again.
        val once = PermissionChecklist.afterAnswer(none, mapOf(contacts to false), emptySet()) { it == contacts }
        assertEquals(none, once)

        // A second "Don't allow" after that rationale: refused for good, only app settings now.
        val second = PermissionChecklist.afterAnswer(once, mapOf(contacts to false), setOf(contacts), noRationale)
        assertEquals(PermissionChecklist.Refusals(forGood = setOf(contacts)), second)
        assertEquals(RowState.OPEN_SETTINGS, PermissionChecklist.state(Item.CONTACTS, facts(refused = second.forGood)))

        // Denied with no rationale twice in a row (refused for good before the shell ever asked): for good too.
        val again = PermissionChecklist.afterAnswer(back, mapOf(contacts to false, sms to false), emptySet(), noRationale)
        assertEquals(PermissionChecklist.Refusals(once = setOf(sms), forGood = setOf(contacts)), again)

        // Granting it later in app settings and answering yes clears both.
        val granted = PermissionChecklist.afterAnswer(again, mapOf(contacts to true, sms to true), emptySet(), noRationale)
        assertEquals(none, granted)
    }

    @Test fun aPermanentDenialIsNeverRequestedAgain() {
        val f = facts(refused = setOf(Manifest.permission.READ_CONTACTS), granted = setOf(Manifest.permission.SEND_SMS))
        val req = PermissionChecklist.request(Step.ACCESS, f)
        assertFalse(Manifest.permission.READ_CONTACTS in req)
        assertFalse("granted ones are not asked", Manifest.permission.SEND_SMS in req)
        assertEquals(listOf(Manifest.permission.READ_SMS, Manifest.permission.RECEIVE_SMS, Manifest.permission.READ_CALL_LOG,
            Manifest.permission.CALL_PHONE, Manifest.permission.READ_PHONE_STATE), req)
        assertTrue(PermissionChecklist.request(Item.CONTACTS, f).isEmpty())
        assertEquals(listOf(Manifest.permission.READ_CALL_LOG), PermissionChecklist.request(Item.CALL_HISTORY, f))
    }

    @Test fun theNearbyRequestAsksBluetoothAndNotifications() {
        assertEquals(bluetooth + Manifest.permission.POST_NOTIFICATIONS, PermissionChecklist.request(Step.NEARBY, facts()).toSet())
        assertTrue(PermissionChecklist.request(Step.NEARBY, facts(granted = bluetooth + Manifest.permission.POST_NOTIFICATIONS)).isEmpty())
    }

    @Test fun everyFeatureRowIsFixedByTheItemThatGrantsWhatTheRouterChecks() {
        for (feature in ServedFeatures.Feature.entries) {
            val item = PermissionChecklist.itemFor(feature)
            when (feature) {
                // A role or a consent decides these, not a runtime permission: no Allow row.
                ServedFeatures.Feature.ANSWER_AND_END_CALLS, ServedFeatures.Feature.USSD -> assertNull("$feature", item)
                else -> {
                    item!!
                    assertEquals(Step.ACCESS, item.step)
                    assertTrue("$feature", item.permissions.containsAll(feature.permissions.map(TelephonyPermission::androidName)))
                }
            }
        }
    }

    @Test fun everyRequestedPermissionIsDeclaredInTheManifest() {
        // The unit tests run in the module directory (apps/android/app).
        val manifest = File("src/main/AndroidManifest.xml").readText()
        for (p in Item.entries.flatMap { it.permissions }) {
            assertTrue(p, manifest.contains("android:name=\"$p\""))
        }
    }

    @Test fun rowsHaveTheirOwnTitlesAndBodies() {
        assertEquals(Item.entries.size, Item.entries.map { it.title }.toSet().size)
        assertEquals(Item.entries.size, Item.entries.map { it.body }.toSet().size)
    }
}
