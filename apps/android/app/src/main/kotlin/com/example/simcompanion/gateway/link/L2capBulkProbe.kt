package com.example.simcompanion.gateway.link

import android.os.Handler
import android.os.SystemClock
import com.example.simcompanion.protocol.ChannelEnd
import com.example.simcompanion.protocol.ChannelHandler
import com.example.simcompanion.protocol.ChannelPurpose
import com.example.simcompanion.protocol.L2capChannel
import com.example.simcompanion.protocol.L2capGatewayChannels

/*
 * DEBUG BUILDS ONLY, and only with the launch extra `--es sc_l2cap_probe "count=20,sizes=16:1024:65000,stale=1"`
 * (scripts/mac/lk1-l2cap-run.sh). Not product code: no feature uses a BULK channel yet.
 *
 * After the first authenticated READY the gateway (ADR-0008 device evidence):
 *  1. offers a BULK channel; the iPhone (launched with `-sc_l2cap_probe_echo YES`) opens, authenticates and binds it;
 *     the gateway sends `count` records of the given sizes (synthetic bytes: a 12-byte header "SCPB", index, size,
 *     then a counter pattern), at most two in flight; the iPhone echoes each; every echo is compared byte for byte;
 *     then the gateway releases the channel (l2cap_release NOT_NEEDED);
 *  2. with stale=1, offers BULK again; the iPhone (`-sc_l2cap_probe_stale YES`) runs this channel's handshake with the
 *     first offer's id, so the gateway must refuse it at message 1; the control session must stay READY;
 *  3. offers BULK once more and echoes one record: a channel works again after the refusal.
 * Lines start with `L2CAP probe`; they carry counts, sizes, timings and the LE CoC packet sizes, never record bytes,
 * keys or QR text.
 */
class L2capBulkProbe(private val plan: Plan, private val handler: Handler, private val log: (String) -> Unit) {
    data class Plan(val count: Int, val sizes: List<Int>, val stale: Boolean, val startDelayMs: Long = 3_000) {
        companion object {
            const val MIN_SIZE = 12
            const val MAX_SIZE = 65_000 // below the largest Noise plaintext (65 519 B)

            /** `count=N,sizes=a:b:c,stale=0|1[,delay_ms=D]`; null when absent or not understood. */
            fun parse(spec: String?): Plan? {
                if (spec.isNullOrBlank()) return null
                val kv = spec.split(',').mapNotNull { p -> p.split('=', limit = 2).takeIf { it.size == 2 }?.let { it[0].trim() to it[1].trim() } }.toMap()
                val count = kv["count"]?.toIntOrNull()?.takeIf { it in 1..1_000 } ?: return null
                val sizes = kv["sizes"]?.split(':')?.map { it.toIntOrNull() ?: return null }?.takeIf { it.isNotEmpty() } ?: listOf(1_024)
                if (sizes.any { it !in MIN_SIZE..MAX_SIZE }) return null
                val delay = kv["delay_ms"]?.toLongOrNull()?.coerceIn(0, 60_000) ?: 3_000
                return Plan(count, sizes, kv["stale"] == "1", delay)
            }
        }
    }

    private var started = false
    private var passed = true

    /** Runs once per process, on the link Handler, after an authenticated READY. */
    fun start(channels: L2capGatewayChannels) {
        if (started) return
        started = true
        log("L2CAP probe start count=${plan.count} sizes=${plan.sizes.joinToString(":")} stale=${if (plan.stale) 1 else 0} in ${plan.startDelayMs} ms")
        handler.postDelayed({
            echoStep(channels, "bulk", plan.count) {
                if (plan.stale) staleStep(channels) { echoStep(channels, "after-refusal", 1) { finish() } } else finish()
            }
        }, plan.startDelayMs)
    }

    private fun finish() = log("L2CAP probe finished pass=$passed")

    private fun now() = SystemClock.elapsedRealtime()

    private fun probeRecord(i: Int, size: Int): ByteArray = ByteArray(size).also { b ->
        b[0] = 'S'.code.toByte(); b[1] = 'C'.code.toByte(); b[2] = 'P'.code.toByte(); b[3] = 'B'.code.toByte()
        for (k in 0 until 4) {
            b[4 + k] = (i ushr (24 - 8 * k)).toByte()
            b[8 + k] = (size ushr (24 - 8 * k)).toByte()
        }
        for (j in 12 until size) b[j] = (i * 31 + j).toByte()
    }

    private fun echoStep(channels: L2capGatewayChannels, label: String, n: Int, next: () -> Unit) {
        val step = object : ChannelHandler {
            var done = false
            var sent = 0
            var echoed = 0
            var bytes = 0L
            var mismatches = 0
            var startedAt = 0L
            val sentAt = LongArray(n)
            var channel: L2capChannel? = null

            fun sizeOf(i: Int) = plan.sizes[i % plan.sizes.size]

            fun sendNext(ch: L2capChannel) {
                while (sent < n && sent - echoed < WINDOW) {
                    val i = sent
                    sentAt[i] = now()
                    if (!ch.send(probeRecord(i, sizeOf(i)))) return fail("send refused at record $i")
                    sent++
                }
            }

            fun fail(why: String) {
                if (done) return
                done = true
                passed = false
                log("L2CAP probe $label FAILED: $why (echoed $echoed of $n)")
                channel?.release()
                next()
            }

            override fun onBound(channel: L2capChannel) {
                this.channel = channel
                startedAt = now()
                log("L2CAP probe $label bound")
                sendNext(channel)
            }

            override fun onRecord(channel: L2capChannel, record: ByteArray) {
                if (done) return
                val i = echoed
                val expected = probeRecord(i, sizeOf(i))
                if (!record.contentEquals(expected)) mismatches++
                bytes += record.size
                echoed++
                log("L2CAP probe echo n=${i + 1} size=${record.size} rtt_ms=${now() - sentAt[i]}${if (record.contentEquals(expected)) "" else " MISMATCH"}")
                if (echoed < n) return sendNext(channel)
                done = true
                val ms = maxOf(1L, now() - startedAt)
                if (mismatches > 0) passed = false
                log("L2CAP probe $label done records=$n bytes_each_way=$bytes ms=$ms kbit_s=${bytes * 8 / ms} mismatches=$mismatches")
                channel.release()
                handler.postDelayed(next, STEP_PAUSE_MS)
            }

            override fun onClosed(channel: L2capChannel, end: ChannelEnd) {
                if (done) return log("L2CAP probe $label closed: $end")
                fail("channel closed: $end")
            }
        }
        when (val r = channels.open(ChannelPurpose.BULK, OFFER_VALID_MS, step)) {
            is L2capGatewayChannels.OpenResult.Offered -> log("L2CAP probe $label offered")
            is L2capGatewayChannels.OpenResult.Failed -> return step.fail("offer failed: ${r.reason}")
        }
        handler.postDelayed({ if (!step.done) step.fail("timeout after ${STEP_TIMEOUT_MS} ms") }, STEP_TIMEOUT_MS)
    }

    private fun staleStep(channels: L2capGatewayChannels, next: () -> Unit) {
        val step = object : ChannelHandler {
            var done = false

            override fun onBound(channel: L2capChannel) {
                passed = false
                log("L2CAP probe stale NOT refused: a channel naming a used offer was bound")
                done = true
                channel.release()
                handler.postDelayed(next, STEP_PAUSE_MS)
            }

            override fun onRecord(channel: L2capChannel, record: ByteArray) {}

            override fun onClosed(channel: L2capChannel, end: ChannelEnd) {
                if (done) return
                done = true
                log("L2CAP probe stale refused: $end")
                handler.postDelayed(next, STEP_PAUSE_MS)
            }
        }
        when (val r = channels.open(ChannelPurpose.BULK, OFFER_VALID_MS, step)) {
            is L2capGatewayChannels.OpenResult.Offered -> log("L2CAP probe stale offered")
            is L2capGatewayChannels.OpenResult.Failed -> {
                passed = false
                log("L2CAP probe stale FAILED: offer failed: ${r.reason}")
                return next()
            }
        }
    }

    private companion object {
        const val WINDOW = 2
        const val OFFER_VALID_MS = 10_000
        const val STEP_TIMEOUT_MS = 120_000L
        const val STEP_PAUSE_MS = 2_000L
    }
}
