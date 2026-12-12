package com.example.simcompanion.gateway.callaudio

import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.Context
import com.example.simcompanion.callaudio.SelfAdbClient
import com.example.simcompanion.gateway.media.FlavorCallAudioPorts
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Pairs with the code [CallAudioPairingReceiver] took from the notification's reply box, as an expedited job (S7 F5).
 * The receiver used to hold its broadcast (`goAsync`) for the whole pairing, whose search for the pairing service alone
 * may take 15 s; a broadcast may be held for about 10 s, and Android raised "Broadcast of Intent …PAIRING_CODE" ANRs on
 * the gateway (EV-SELFADB-S7-1). Android's own advice for longer work after a broadcast is a job; an expedited one starts
 * at once and keeps the process running while it pairs.
 *
 * The code never leaves this process: it waits in [Pending] (one slot, a newer reply replaces it, the job takes it
 * once), not in the job's extras, which Android keeps and prints in its job dump. A job that finds no code (taken
 * already, or the process ended in between) ends at once; the person types the code again.
 */
class CallAudioPairingJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        val app = applicationContext
        val route = FlavorCallAudioPorts.route(app)
        return run(
            code = Pending.take(),
            hold = route::acquire,
            pair = route::pair,
            answer = { CallAudioPairingNotice.answer(app, it) },
            finished = { jobFinished(params, false) },
        )
    }

    /** Stopped by Android (a time limit): not run again; a pairing still under way answers in the notification. */
    override fun onStopJob(params: JobParameters): Boolean = false

    /** The code waiting for the job. */
    internal object Pending {
        private val code = AtomicReference<String?>(null)

        fun put(value: String) = code.set(value)

        fun take(): String? = code.getAndSet(null)
    }

    companion object {
        const val JOB_ID = 0x5CA1

        /** Leaves [code] for the job and schedules it; false when Android refused the job (the receiver answers then). */
        fun schedule(context: Context, code: String): Boolean {
            Pending.put(code)
            val info = JobInfo.Builder(JOB_ID, ComponentName(context, CallAudioPairingJob::class.java))
                .setExpedited(true)
                .build()
            val scheduler = context.getSystemService(JobScheduler::class.java) ?: return false.also { Pending.take() }
            return (scheduler.schedule(info) == JobScheduler.RESULT_SUCCESS).also { ok -> if (!ok) Pending.take() }
        }

        /**
         * The job's work: with no [code] it ends at once (false: nothing runs on); otherwise it holds the route for the
         * attempt (the process may have started just for this), pairs, answers in the notification, releases the route
         * and calls [finished], once (true: the work goes on after this call). The setup page or the link service holds
         * the route again to connect.
         */
        internal fun run(
            code: String?,
            hold: () -> AutoCloseable,
            pair: (String, (SelfAdbClient.PairResult) -> Unit) -> Unit,
            answer: (SelfAdbClient.PairResult) -> Unit,
            finished: () -> Unit,
        ): Boolean {
            if (code == null) return false
            val held = hold()
            val once = AtomicBoolean(false)
            pair(code) { result ->
                if (once.compareAndSet(false, true)) {
                    answer(result)
                    held.close()
                    finished()
                }
            }
            return true
        }
    }
}
