package com.example.simcompanion.gateway.telephony.common

/**
 * A key for matching two spellings of one phone number locally ("+98 912 …" and "0912 …"): its digits, with
 * Persian and Arabic-Indic digits read as ASCII, last nine kept. Only for matching (block list, contacts): the number
 * actually dialed or sent is never changed (spec §17 "Normalize numbers for local matching without changing the number
 * actually dialed/sent"). Alphanumeric senders ("Bank") have no key and never match a number.
 */
fun numberKey(number: String): String {
    val digits = StringBuilder()
    for (ch in number) {
        val d = when (ch) {
            in '0'..'9' -> ch
            in '۰'..'۹' -> '0' + (ch - '۰') // Extended Arabic-Indic (Persian)
            in '٠'..'٩' -> '0' + (ch - '٠') // Arabic-Indic
            else -> null
        }
        if (d != null) digits.append(d)
    }
    return digits.takeLast(9).toString()
}
