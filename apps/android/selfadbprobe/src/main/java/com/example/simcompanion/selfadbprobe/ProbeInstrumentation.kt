package com.example.simcompanion.selfadbprobe

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import android.util.Log

/**
 * `am instrument -w -e cmd <step> [-e code NNNNNN] [-e host loopback|resolved] [-e seconds N]
 *  com.example.simcompanion.selfadbprobe/.ProbeInstrumentation`
 *
 * Each result line goes to logcat (tag SelfAdbProbe) and back to the adb command as an INSTRUMENTATION_STATUS. Lines
 * never carry the phone's serial, addresses, adbd's GUID or certificate fingerprints: only kinds, counts and verdicts.
 */
class ProbeInstrumentation : Instrumentation() {
    private var arguments: Bundle = Bundle()

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        this.arguments = arguments ?: Bundle()
        start()
    }

    override fun onStart() {
        super.onStart()
        var verdict = "ERROR"
        try {
            verdict = Probe(targetContext, arguments, ::line).run()
        } catch (t: Throwable) {
            line("EXCEPTION ${t.javaClass.name}: ${Probe.safe(t.message)}")
            var c = t.cause
            while (c != null) {
                line("  cause ${c.javaClass.name}: ${Probe.safe(c.message)}")
                c = c.cause
            }
        }
        line("VERDICT $verdict")
        finish(Activity.RESULT_OK, Bundle().apply { putString("verdict", verdict) })
    }

    private fun line(text: String) {
        Log.i(TAG, text)
        sendStatus(0, Bundle().apply { putString("probe", text) })
    }

    companion object {
        const val TAG = "SelfAdbProbe"
    }
}
