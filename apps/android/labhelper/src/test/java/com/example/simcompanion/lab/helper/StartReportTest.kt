package com.example.simcompanion.lab.helper

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.lang.reflect.InvocationTargetException

/**
 * The helper's START answer (audio r2 U2): `started` only when capture opened; each direction listed; errors name the
 * method and the exception class only. Host test with synthetic exceptions; no call, no phone, no audio.
 */
class StartReportTest {
    @Test fun captureOpenAndInjectFailedIsStartedWithTheInjectError() {
        val o = StartReport.build(16000, "intercept", null, "intercept", IllegalStateException("x"), null)
        assertTrue(o.getBoolean("started"))
        assertTrue(o.getBoolean("captureOpen"))
        assertFalse(o.getBoolean("injectOpen"))
        assertEquals("intercept", o.getString("capture"))
        assertEquals("intercept", o.getString("inject"))
        assertTrue("no routing without an open track", o.isNull("routedToCall"))
        assertEquals(16000, o.getInt("rate"))
        val errors = o.getJSONArray("errors")
        assertEquals(1, errors.length())
        assertEquals("inject:intercept IllegalStateException", errors.getString(0))
    }

    @Test fun captureFailedIsNotStarted() {
        val o = StartReport.build(16000, "voice_downlink", UnsupportedOperationException("y"), "telephony_tx", null, true)
        assertFalse(o.getBoolean("started"))
        assertFalse(o.getBoolean("captureOpen"))
        assertTrue(o.getBoolean("injectOpen"))
        assertTrue(o.getBoolean("routedToCall"))
        assertEquals("capture:voice_downlink UnsupportedOperationException", o.getJSONArray("errors").getString(0))

        val both = StartReport.build(16000, "intercept", SecurityException("z"), "intercept", SecurityException("z"), null)
        assertFalse(both.getBoolean("started"))
        assertEquals(2, both.getJSONArray("errors").length())
    }

    @Test fun bothOpenIsStartedWithNoErrors() {
        val o = StartReport.build(16000, "intercept", null, "telephony_tx", null, false)
        assertTrue(o.getBoolean("started"))
        assertFalse(o.getBoolean("routedToCall"))
        assertEquals(0, o.getJSONArray("errors").length())
    }

    @Test fun errorTextsCarryMethodNamesAndExceptionClassesOnly() {
        // A message (and a wrapped cause's message) that could carry a device, path or package name never appears;
        // reflection's wrapper is unwrapped to the root class.
        val secret = "SM-X000 /dev/snd/pcmC0D1c com.example.private 123456789"
        val wrapped = InvocationTargetException(IllegalStateException(secret), secret)
        val o = StartReport.build(16000, "intercept", wrapped, "telephony_tx", RuntimeException(secret, Exception(secret)), null)
        val text = o.toString()
        assertFalse(text, text.contains("SM-X000") || text.contains("/dev/") || text.contains("private") || text.contains("123456789"))
        val errors = o.getJSONArray("errors")
        assertEquals("capture:intercept IllegalStateException", errors.getString(0))
        assertEquals("inject:telephony_tx Exception", errors.getString(1))
        for (i in 0 until errors.length()) {
            assertTrue(errors.getString(i), Regex("^(capture|inject):[a-z_]+ [A-Za-z]+$").matches(errors.getString(i)))
        }
    }
}
