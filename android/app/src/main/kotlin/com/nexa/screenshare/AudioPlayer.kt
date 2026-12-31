package com.nexa.screenshare

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import java.util.concurrent.LinkedBlockingQueue

/**
 * Plays PCM16 audio received from the peer through an [AudioTrack] in
 * streaming mode. [feed] never blocks the platform thread: chunks go into a
 * bounded queue drained by a writer thread. If the queue is full (network
 * faster than playback) the oldest chunk is dropped so latency stays low.
 */
object AudioPlayer {

    private const val MAX_QUEUED_CHUNKS = 64

    private val queue = LinkedBlockingQueue<ByteArray>(MAX_QUEUED_CHUNKS)

    @Volatile
    private var track: AudioTrack? = null

    @Volatile
    private var running = false

    private var writerThread: Thread? = null
    private var currentSampleRate = 0
    private var currentChannels = 0

    @Synchronized
    fun start(sampleRate: Int, channels: Int): Boolean {
        if (running && sampleRate == currentSampleRate && channels == currentChannels) {
            return true
        }
        stopInternal()

        val channelMask = when (channels) {
            1 -> AudioFormat.CHANNEL_OUT_MONO
            2 -> AudioFormat.CHANNEL_OUT_STEREO
            else -> return false
        }
        if (sampleRate <= 0) return false

        val minBuffer = AudioTrack.getMinBufferSize(
            sampleRate, channelMask, AudioFormat.ENCODING_PCM_16BIT
        )
        if (minBuffer <= 0) return false

        val newTrack = try {
            AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(channelMask)
                        .build()
                )
                .setBufferSizeInBytes(minBuffer * 2)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
        } catch (e: Exception) {
            EventBus.error("Could not create audio player: ${e.message}")
            return false
        }

        if (newTrack.state != AudioTrack.STATE_INITIALIZED) {
            newTrack.release()
            EventBus.error("Could not initialise audio player")
            return false
        }

        track = newTrack
        currentSampleRate = sampleRate
        currentChannels = channels
        running = true
        newTrack.play()

        writerThread = Thread({
            while (running) {
                val chunk = try {
                    queue.take()
                } catch (e: InterruptedException) {
                    break
                }
                val current = track ?: break
                try {
                    // Blocking write paces this thread to real playback speed.
                    current.write(chunk, 0, chunk.size)
                } catch (e: Exception) {
                    break
                }
            }
        }, "nexa-audio-player").apply {
            isDaemon = true
            start()
        }
        return true
    }

    fun feed(pcm: ByteArray): Boolean {
        if (!running || track == null) return false
        if (!queue.offer(pcm)) {
            // Drop the oldest chunk to keep latency bounded, then retry once.
            queue.poll()
            return queue.offer(pcm)
        }
        return true
    }

    @Synchronized
    fun stop(): Boolean {
        val wasRunning = running
        stopInternal()
        return wasRunning
    }

    private fun stopInternal() {
        running = false
        queue.clear()
        writerThread?.interrupt()
        writerThread = null
        track?.let {
            try {
                it.pause()
                it.flush()
                it.stop()
            } catch (e: Exception) {
                // Track may already be stopped; releasing is what matters.
            }
            it.release()
        }
        track = null
        currentSampleRate = 0
        currentChannels = 0
    }
}
