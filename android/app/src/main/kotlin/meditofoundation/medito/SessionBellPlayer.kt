@file:androidx.media3.common.util.UnstableApi
package meditofoundation.medito

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.exoplayer.ExoPlayer

/** Native scheduling continues with the screen locked, without a Dart timer. */
internal class SessionBellPlayer(context: Context, private val primary: Player) : Player.Listener {
    companion object {
        const val URI = "medito://session-bells"
        private const val ASSETS = "asset:///flutter_assets/assets/audio"
        private const val BELL = "$ASSETS/session_bell_v3.wav"
        // The same bowl struck slightly differently. Each bell uses a different
        // one from the bell before, so repeated bells do not sound like one
        // recording.
        private val STRIKES = listOf(
            BELL,
            "$ASSETS/session_bell_v3_b.wav",
            "$ASSETS/session_bell_v3_c.wav",
            "$ASSETS/session_bell_v3_d.wav",
        )
        // Three strikes, for the end of the session only.
        private const val END_BELL = "$ASSETS/session_bell_end_v1.wav"
    }
    private val handler = Handler(Looper.getMainLooper())
    private val schedule = SessionBellSchedule()
    private val bell = ExoPlayer.Builder(context).build().apply {
        setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).build(), false)
        setHandleAudioBecomingNoisy(true)
        setWakeMode(C.WAKE_MODE_LOCAL)
        addListener(object : Player.Listener {
            override fun onPlayerError(error: PlaybackException) {
                ringing = false
                Log.e("BELLS", "Bell playback failed", error)
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (playbackState == Player.STATE_ENDED) ringing = false
            }
        })
    }
    private var enabled = false
    private var loaded: String? = null
    private var lastStrike: String? = null

    // A cue has fired and its bell has not finished sounding. The schedule
    // consumes a cue as it reports it, so a bell paused before it made any
    // progress (the primary stalled just as it rang) has to be resumed from
    // this flag; its position is still zero.
    private var ringing = false
    private val tick = object : Runnable {
        override fun run() {
            update()
            if (enabled) handler.postDelayed(this, 100)
        }
    }

    init { primary.addListener(this) }

    fun enable(volume: Float, pattern: String) {
        if (enabled && schedule.pattern == pattern) return
        schedule.pattern = pattern
        disable()
        enabled = true
        schedule.reset()
        bell.volume = volume
        bell.setMediaItem(MediaItem.fromUri(BELL))
        loaded = BELL
        bell.prepare()
        handler.post(tick)
    }

    fun setVolume(volume: Float) { bell.volume = volume }

    fun disable() {
        enabled = false
        ringing = false
        handler.removeCallbacks(tick)
        bell.stop()
    }

    fun reset() {
        ringing = false
        schedule.reset()
        bell.pause()
    }

    // The first bell is the one already loaded, so it starts without a wait.
    private fun nextStrike(): String =
        (lastStrike?.let { last -> (STRIKES - last).random() } ?: BELL).also { lastStrike = it }

    private fun ring(end: Boolean) {
        ringing = true
        val uri = if (end) END_BELL else nextStrike()
        if (uri != loaded) {
            // Setting the item also returns the player to its start.
            bell.setMediaItem(MediaItem.fromUri(uri))
            loaded = uri
        } else {
            bell.seekTo(0)
        }
        if (bell.playbackState == Player.STATE_IDLE) bell.prepare()
        bell.play()
    }

    private fun update() {
        if (!enabled) return
        if (primary.playbackState == Player.STATE_ENDED) {
            ringing = false
            bell.pause()
            return
        }
        if (!primary.isPlaying) { bell.pause(); return }
        if (schedule.update(primary.currentPosition, primary.duration, primary.playbackParameters.speed.toDouble())) ring(schedule.lastCueWasEnd)
        else if (ringing && !bell.playWhenReady) {
            if (bell.playbackState == Player.STATE_IDLE) bell.prepare()
            bell.play()
        }
    }

    override fun onEvents(player: Player, events: Player.Events) { update() }

    override fun onPositionDiscontinuity(old: Player.PositionInfo, new: Player.PositionInfo, reason: Int) {
        if (reason == Player.DISCONTINUITY_REASON_AUTO_TRANSITION) schedule.reset()
        else if (reason == Player.DISCONTINUITY_REASON_SEEK) {
            ringing = false
            bell.pause()
            schedule.seek(new.positionMs, primary.duration, primary.playbackParameters.speed.toDouble())
        }
        update()
    }

    fun release() {
        disable()
        primary.removeListener(this)
        bell.release()
    }
}
