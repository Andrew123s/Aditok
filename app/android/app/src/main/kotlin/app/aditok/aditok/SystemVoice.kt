package app.aditok.aditok

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** The German voice that came with this phone. It works without internet. */
class SystemVoice(context: Context) {
    private val folder = context.cacheDir
    private val opened = CountDownLatch(1)
    private val waiting = ConcurrentHashMap<String, CountDownLatch>()
    private val failed = ConcurrentHashMap.newKeySet<String>()
    private val count = AtomicInteger()

    @Volatile private var works = false
    private val engine: TextToSpeech = TextToSpeech(context) { status ->
        works = status == TextToSpeech.SUCCESS
        opened.countDown()
    }

    private val german: Boolean by lazy {
        val offline = engine.voices.orEmpty().filter {
            // Some engines say "deu" and others "de".
            it.locale.language in setOf("de", "deu") && !it.isNetworkConnectionRequired &&
                TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features
        }
        val best = offline.filter { it.locale.country in setOf("DE", "DEU") }.ifEmpty { offline }
            .maxWithOrNull(compareBy({ it.quality }, { -it.latency }))
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String) = Unit
            override fun onDone(id: String) = finish(id)
            override fun onError(id: String, code: Int) = fail(id)

            @Deprecated("Deprecated in Java")
            override fun onError(id: String) = fail(id)
        })
        if (best != null) {
            engine.setVoice(best) == TextToSpeech.SUCCESS
        } else {
            false
        }
    }

    private fun finish(id: String) {
        waiting.remove(id)?.countDown()
    }

    private fun fail(id: String) {
        failed.add(id)
        finish(id)
    }

    /** The sentence as a WAV file, or null when this phone has no German voice. Not on the main thread. */
    @Synchronized
    fun say(text: String, slow: Boolean): ByteArray? {
        if (!opened.await(5, TimeUnit.SECONDS) || !works || !german) return null
        val id = "aditok-${count.incrementAndGet()}"
        val file = File(folder, "$id.wav")
        val done = CountDownLatch(1)
        waiting[id] = done
        engine.setSpeechRate(if (slow) 0.7f else 0.95f)
        try {
            if (engine.synthesizeToFile(text, null, file, id) != TextToSpeech.SUCCESS) return null
            if (!done.await(10, TimeUnit.SECONDS) || failed.remove(id)) return null
            return file.readBytes().takeIf { it.size > 44 }
        } finally {
            waiting.remove(id)
            file.delete()
        }
    }

    fun close() = engine.shutdown()
}
