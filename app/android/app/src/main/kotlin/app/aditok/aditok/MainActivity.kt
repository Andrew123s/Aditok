package app.aditok.aditok

import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val started = lazy { SystemVoice(applicationContext) }
    private val speech by started

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aditok/files")
            .setMethodCallHandler { call, result ->
                val work: () -> Any? = when (call.method) {
                    "voice" -> ::voice
                    "say" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val slow = call.argument<Boolean>("slow") == true
                        val language = call.argument<String>("language").orEmpty()
                        ({ speech.say(text, language, slow) })
                    }
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                thread {
                    val found = runCatching(work)
                    Handler(Looper.getMainLooper()).post {
                        found.fold(result::success) { result.error(call.method, it.message, null) }
                    }
                }
            }
    }

    override fun onDestroy() {
        if (started.isInitialized()) speech.close()
        super.onDestroy()
    }

    /** The speech models can only be read as files, so they are copied out of the app once. */
    private fun voice(): String? {
        val names = assets.list("voice").orEmpty()
        if (names.isEmpty()) return null
        val folder = File(noBackupFilesDir, "voice").apply { mkdirs() }
        folder.listFiles().orEmpty().filter { it.name !in names }.forEach { it.delete() }
        for (name in names) {
            val file = File(folder, name)
            // Asked this way because the licence and other texts are compressed in the app.
            val size = assets.open("voice/$name").use { it.available().toLong() }
            if (file.length() == size) continue
            // Under another name until it is whole, in case the app is closed meanwhile.
            val part = File(folder, "$name.part")
            assets.open("voice/$name").use { from -> part.outputStream().use { from.copyTo(it, 1 shl 20) } }
            if (!part.renameTo(file)) throw IOException("cannot write $name")
        }
        return folder.path
    }
}
