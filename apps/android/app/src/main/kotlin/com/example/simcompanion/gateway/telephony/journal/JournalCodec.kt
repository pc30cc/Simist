package com.example.simcompanion.gateway.telephony.journal

import com.example.simcompanion.gateway.telephony.common.Failure
import com.example.simcompanion.gateway.telephony.common.FailurePhase
import com.example.simcompanion.gateway.telephony.common.Refusal
import com.example.simcompanion.gateway.telephony.common.UncertainReason
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * The journal's file format "TJ1": a header line `TJ1\t<nextRequestCode>` and one tab-separated line per entry.
 * Every field is percent-escaped (`%`, tab, CR, LF), so opaque ids from the peer cannot break the format. A line that
 * does not parse makes the whole file unreadable (an error, never a silently shorter journal).
 */
object JournalCodec {
    private const val MAGIC = "TJ1"
    private const val FIELDS = 15

    fun encode(snapshot: JournalSnapshot): String = buildString {
        append(MAGIC).append('\t').append(snapshot.nextRequestCode).append('\n')
        for (e in snapshot.entries) {
            val f = listOf(
                e.key.peerId, e.key.kind.name, e.key.operationId, e.fingerprint, e.state.name,
                e.createdWallMillis.toString(), e.updatedWallMillis.toString(), e.bootId?.toString(),
                e.deadlineElapsedMillis?.toString(), e.refusal?.name, e.uncertain?.name,
                e.failure?.let { "${it.phase.name}:${it.code ?: ""}" }, e.requestCode?.toString(), e.callId, e.payload,
            )
            append(f.joinToString("\t") { it?.let(::escape) ?: "-" }).append('\n')
        }
    }

    fun decode(text: String): JournalSnapshot {
        val lines = text.split('\n').filter { it.isNotEmpty() }
        if (lines.isEmpty()) return JournalSnapshot(1, emptyList())
        val head = lines[0].split('\t')
        if (head.size != 2 || head[0] != MAGIC) throw IOException("not a TJ1 journal")
        val next = head[1].toIntOrNull() ?: throw IOException("bad request-code counter")
        val entries = lines.drop(1).mapIndexed { i, line ->
            val f = line.split('\t').map { if (it == "-") null else unescape(it) }
            if (f.size != FIELDS) throw IOException("journal line ${i + 2}: ${f.size} fields")
            try {
                JournalEntry(
                    key = OperationKey(f[0]!!, OperationKind.valueOf(f[1]!!), f[2]!!),
                    fingerprint = f[3]!!,
                    state = OperationState.valueOf(f[4]!!),
                    createdWallMillis = f[5]!!.toLong(),
                    updatedWallMillis = f[6]!!.toLong(),
                    bootId = f[7]?.toLong(),
                    deadlineElapsedMillis = f[8]?.toLong(),
                    refusal = f[9]?.let(Refusal::valueOf),
                    uncertain = f[10]?.let(UncertainReason::valueOf),
                    failure = f[11]?.let {
                        val (phase, code) = it.split(':', limit = 2)
                        Failure(FailurePhase.valueOf(phase), code.takeIf { c -> c.isNotEmpty() }?.toInt())
                    },
                    requestCode = f[12]?.toInt(),
                    callId = f[13],
                    payload = f[14],
                )
            } catch (e: RuntimeException) {
                throw IOException("journal line ${i + 2} does not parse", e)
            }
        }
        return JournalSnapshot(next, entries)
    }

    private fun escape(s: String): String = buildString {
        for (c in s) when (c) {
            '%' -> append("%25")
            '\t' -> append("%09")
            '\n' -> append("%0A")
            '\r' -> append("%0D")
            '-' -> if (s == "-") append("%2D") else append(c)
            else -> append(c)
        }
    }

    private fun unescape(s: String): String {
        if ('%' !in s) return s
        val out = StringBuilder()
        var i = 0
        while (i < s.length) {
            val c = s[i]
            if (c == '%' && i + 2 < s.length) {
                out.append(s.substring(i + 1, i + 3).toInt(16).toChar())
                i += 3
            } else {
                out.append(c)
                i++
            }
        }
        return out.toString()
    }
}

/**
 * The journal in one file under the app's no-backup directory, replaced atomically (write a temporary file, sync it,
 * rename). A missing file is an empty journal; a file that does not parse is an error the caller must surface.
 */
class FileJournalStore(private val file: File) : JournalStore {
    override fun load(): JournalSnapshot {
        if (!file.exists()) return JournalSnapshot(1, emptyList())
        return JournalCodec.decode(file.readText(Charsets.UTF_8))
    }

    override fun save(snapshot: JournalSnapshot) {
        file.parentFile?.mkdirs()
        val tmp = File(file.parentFile, file.name + ".tmp")
        FileOutputStream(tmp).use { out ->
            out.write(JournalCodec.encode(snapshot).toByteArray(Charsets.UTF_8))
            out.fd.sync()
        }
        Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
}
