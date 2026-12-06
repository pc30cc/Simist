package com.example.simcompanion.lab.helper

import org.json.JSONArray
import org.json.JSONObject

/**
 * The helper's answer to START (an INFO frame), built here without Android so that it is host-tested (audio r2 U2).
 *
 * `started` is true **only when the downlink capture opened**. Without capture the bridge carries no audio at all:
 * LabMediaPort takes one uplink frame per captured downlink frame, so nothing paces the uplink either. Until now the
 * helper answered `started: true` whatever happened, and a pump could run with no audio and no retry.
 *
 * Each direction is listed with the method asked for and whether it opened. An error names the direction, the method
 * and the root exception's class only, never its message (a message can carry device, path or package names). Logs
 * and the INFO carry no audio.
 */
object StartReport {
    /**
     * The START INFO. [captureError]/[injectError] are null when that direction opened; [routedToCall] is whether the
     * open injection track routed to the call's uplink device (null when injection did not open).
     */
    fun build(
        rate: Int,
        captureMethod: String,
        captureError: Throwable?,
        injectMethod: String,
        injectError: Throwable?,
        routedToCall: Boolean?,
    ): JSONObject {
        val errors = JSONArray()
        captureError?.let { errors.put(error("capture", captureMethod, it)) }
        injectError?.let { errors.put(error("inject", injectMethod, it)) }
        return JSONObject()
            .put("started", captureError == null)
            .put("rate", rate)
            .put("capture", captureMethod)
            .put("captureOpen", captureError == null)
            .put("inject", injectMethod)
            .put("injectOpen", injectError == null)
            .put("routedToCall", if (injectError == null) (routedToCall ?: JSONObject.NULL) else JSONObject.NULL)
            .put("errors", errors)
    }

    /** `direction:method ExceptionClass`, the class of the root cause (reflection wraps the real one). */
    fun error(direction: String, method: String, t: Throwable): String {
        val root = generateSequence(t) { it.cause }.last()
        return "$direction:$method ${root.javaClass.simpleName}"
    }
}
