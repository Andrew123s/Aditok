package app.aditok.aditok

import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private val started = lazy { SystemVoice(applicationContext) }
    private val speech by started

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aditok/files")
            .setMethodCallHandler { call, result ->
                val work: () -> Any? = when (call.method) {
                    // The speech models can be downloaded again, so they stay out of the phone's backups.
                    "folder" -> ({ File(noBackupFilesDir, "voice").path })
                    "voices" -> {
                        val languages = call.argument<List<String>>("languages").orEmpty()
                        ({ speech.knows(languages) })
                    }
                    "say" -> {
                        val text = call.argument<String>("text").orEmpty()
                        val slow = call.argument<Boolean>("slow") == true
                        val language = call.argument<String>("language").orEmpty()
                        ({ speech.say(text, language, slow) })
                    }
                    // During a call. The window belongs to this thread, so it is done at once.
                    "awake" -> {
                        if (call.argument<Boolean>("on") == true) window.addFlags(FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(FLAG_KEEP_SCREEN_ON)
                        return@setMethodCallHandler result.success(null)
                    }
                    // The phone's own page for sending a text with another app.
                    "share" -> {
                        val text = Intent(Intent.ACTION_SEND).setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text"))
                        startActivity(Intent.createChooser(text, null))
                        return@setMethodCallHandler result.success(null)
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
}
