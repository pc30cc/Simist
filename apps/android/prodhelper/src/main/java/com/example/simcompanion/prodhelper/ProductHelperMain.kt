package com.example.simcompanion.prodhelper

import android.os.Process
import com.example.simcompanion.selfadb.helper.FaultCode
import com.example.simcompanion.selfadb.helper.HelperLaunch
import com.example.simcompanion.selfadb.helper.HelperMessage
import com.example.simcompanion.selfadb.helper.HelperSession
import com.example.simcompanion.selfadb.helper.HelperWire
import java.io.BufferedOutputStream
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream
import java.io.PrintStream
import kotlin.system.exitProcess

/**
 * The product call-audio helper's entry point (WS-SELFADB S3). Started by the gateway app over its own adb
 * connection with the command [HelperLaunch.command] builds; runs as the shell uid; speaks [HelperWire] on
 * stdin/stdout through [HelperSession]; exits when the app's stream ends.
 *
 * It refuses to run as anything but the shell uid: not as an app (it could not capture anyway) and never as root.
 */
object ProductHelperMain {
    @JvmStatic
    fun main(args: Array<String>) {
        // stdout carries the frames and nothing else: keep every other writer off it.
        val frames: OutputStream = BufferedOutputStream(FileOutputStream(FileDescriptor.out), 8192)
        val sink = PrintStream(OutputStream.nullOutputStream())
        System.setOut(sink)
        System.setErr(sink)
        if (HelperLaunch.parseArgs(args) == null) {
            ShellEnv.log("refused: wrong arguments")
            exitProcess(2)
        }
        if (Process.myUid() != Process.SHELL_UID) {
            ShellEnv.log("refused: not the shell uid")
            fault(frames, FaultCode.ENVIRONMENT)
            exitProcess(5)
        }
        val audio = try {
            ShellEnv.init()
            AndroidHelperAudio()
        } catch (t: Throwable) {
            ShellEnv.log("environment failed: ${t.javaClass.simpleName}")
            fault(frames, FaultCode.ENVIRONMENT)
            exitProcess(5)
        }
        val code = HelperSession(
            input = FileInputStream(FileDescriptor.`in`),
            output = frames,
            audio = audio,
            uid = Process.myUid(),
            pid = Process.myPid(),
            log = ShellEnv::log,
            startThread = { name, body ->
                Thread({
                    runCatching { Process.setThreadPriority(Process.THREAD_PRIORITY_URGENT_AUDIO) }
                    body()
                }, name).apply { isDaemon = true; start() }
            },
        ).run()
        ShellEnv.log("exit $code")
        exitProcess(code)
    }

    private fun fault(out: OutputStream, code: FaultCode) {
        runCatching { HelperWire.write(out, HelperMessage.Fault(code)) }
    }
}
