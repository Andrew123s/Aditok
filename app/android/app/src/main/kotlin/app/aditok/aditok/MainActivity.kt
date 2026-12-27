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
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aditok/files")
            .setMethodCallHandler { call, result ->
                if (call.method != "voice") return@setMethodCallHandler result.notImplemented()
                thread {
                    val found = runCatching { voice() }
                    Handler(Looper.getMainLooper()).post {
                        found.fold(result::success) { result.error("voice", it.message, null) }
                    }
                }
            }
    }

    /** The speech models can only be read as files, so they are copied out of the app once. */
    private fun voice(): String? {
        val names = assets.list("voice").orEmpty()
        if (names.isEmpty()) return null
        val folder = File(noBackupFilesDir, "voice").apply { mkdirs() }
        folder.listFiles().orEmpty().filter { it.name !in names }.forEach { it.delete() }
        for (name in names) {
            val file = File(folder, name)
            val size = assets.openFd("voice/$name").use { it.length }
            if (file.length() == size) continue
            // Under another name until it is whole, in case the app is closed meanwhile.
            val part = File(folder, "$name.part")
            assets.open("voice/$name").use { from -> part.outputStream().use { from.copyTo(it, 1 shl 20) } }
            if (!part.renameTo(file)) throw IOException("cannot write $name")
        }
        return folder.path
    }
}
