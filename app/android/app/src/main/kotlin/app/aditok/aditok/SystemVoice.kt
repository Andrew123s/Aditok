package app.aditok.aditok

import android.content.Context
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import java.io.File
import java.util.Locale
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/** The voices that came with this phone. They work without internet. */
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

    /** The regions that the courses teach. */
    private val regions = mapOf(
        "de" to "DE", "en" to "GB", "es" to "ES", "fr" to "FR", "nl" to "NL", "pt" to "BR",
    )
    private val best = HashMap<String, Voice?>()

    private fun find(language: String): Voice? {
        val wanted = Locale(language)
        // Some engines say "deu" and others "de".
        val offline = engine.voices.orEmpty().filter {
            it.locale.isO3() == wanted.isO3() && !it.isNetworkConnectionRequired &&
                TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features
        }
        val region = regions[language]?.let { Locale(language, it).isO3Country }
        return offline.filter { runCatching { it.locale.isO3Country }.getOrNull() == region }
            .ifEmpty { offline }
            .maxWithOrNull(compareBy({ it.quality }, { -it.latency }))
    }

    /** Those of the languages that this phone can read aloud. Not on the main thread. */
    @Synchronized
    fun knows(languages: List<String>): List<String> =
        if (!opened.await(5, TimeUnit.SECONDS) || !works) emptyList()
        else languages.filter { best.getOrPut(it) { find(it) } != null }

    private var listens = false

    private fun Locale.isO3() = runCatching { isO3Language }.getOrDefault(language)

    private fun listen() =
        engine.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(id: String) = Unit
            override fun onDone(id: String) = finish(id)
            override fun onError(id: String, code: Int) = fail(id)

            @Deprecated("Deprecated in Java")
            override fun onError(id: String) = fail(id)
        })

    private fun finish(id: String) {
        waiting.remove(id)?.countDown()
    }

    private fun fail(id: String) {
        failed.add(id)
        finish(id)
    }

    /** The sentence as a WAV file, or null when this phone has no voice for the language. Not on the main thread. */
    @Synchronized
    fun say(text: String, language: String, slow: Boolean): ByteArray? {
        if (!opened.await(5, TimeUnit.SECONDS) || !works) return null
        if (!listens) listen()
        listens = true
        val voice = best.getOrPut(language) { find(language) } ?: return null
        if (engine.setVoice(voice) != TextToSpeech.SUCCESS) return null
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
