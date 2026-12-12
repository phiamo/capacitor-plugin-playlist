package org.dwbn.plugins.playlist.manager

import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import org.dwbn.plugins.playlist.AudioDrm

/**
 * Playback decisions that keep the Media3 playlist behaving like the former PlaylistCore stack.
 * Pure functions so JVM tests pin the parity rules.
 */
object PlaylistPlaybackPolicy {
    /** PlaylistCore skipped a failing item up to this many times in a row before giving up. */
    const val MAX_SEQUENTIAL_ERRORS = 3

    /**
     * Rebuffer/position-freeze tolerance (ms) before a track that still claims PLAYING is reported
     * as truly stalled (issue #143: a mid-stream network loss can leave ExoPlayer's own
     * `playbackState` at STATE_READY/isPlaying=true indefinitely, so `currentPosition` failing to
     * advance is the only reliable signal — not a `Player.Listener` state transition). Overridable
     * per-host via `AudioPlayerOptions.stallTimeoutMs` (a reporter's own watchdog used 6s).
     */
    const val STALL_THRESHOLD_MS = 10_000L

    /** True once [msSinceLastProgress] exceeds [thresholdMs] for a normal micro-buffering hiccup. */
    @JvmStatic
    fun hasStalled(msSinceLastProgress: Long, thresholdMs: Long = STALL_THRESHOLD_MS): Boolean =
        msSinceLastProgress >= thresholdMs

    /**
     * PlaylistCore never repeated a single item: with one item `next` was unavailable even when
     * looping, so playback stopped at its end. Media3 `REPEAT_MODE_ALL` would restart it forever.
     */
    @JvmStatic
    fun repeatMode(loop: Boolean, itemCount: Int): Int =
        if (loop && itemCount > 1) Player.REPEAT_MODE_ALL else Player.REPEAT_MODE_OFF

    @JvmStatic
    fun nextAvailable(index: Int, itemCount: Int, loop: Boolean): Boolean {
        if (itemCount <= 1) {
            return false
        }
        val isAtEnd = index + 1 >= itemCount
        return if (isAtEnd) loop else index + 1 in 0 until itemCount
    }

    /**
     * Window index for [Player.seekTo] after a failed item, matching [PlaylistManager.skipFailedItem]:
     * next item, or wrap to 0 at the end of the list.
     */
    @JvmStatic
    fun errorSkipWindowIndex(failedIndex: Int, itemCount: Int): Int {
        if (itemCount <= 0) {
            return 0
        }
        return if (failedIndex + 1 >= itemCount) 0 else failedIndex + 1
    }

    @JvmStatic
    fun previousAvailable(index: Int, loop: Boolean, itemCount: Int): Boolean {
        if (itemCount <= 0) {
            return false
        }
        return index > 0 || loop
    }

    /**
     * Window index for [Player.seekTo] when skipping forward, matching [PlaylistManager.skipToNext]:
     * next item, or wrap to 0 at the end of the list when looping.
     */
    @JvmStatic
    fun nextSkipIndex(fromIndex: Int, itemCount: Int, loop: Boolean): Int =
        if (fromIndex + 1 >= itemCount && loop) 0 else fromIndex + 1

    /**
     * Window index for [Player.seekTo] when skipping backward, matching
     * [PlaylistManager.skipToPrevious]: previous item, or wrap to the last item when looping.
     */
    @JvmStatic
    fun previousSkipIndex(fromIndex: Int, itemCount: Int, loop: Boolean): Int =
        if (fromIndex <= 0 && loop) itemCount - 1 else fromIndex - 1

    /**
     * Queued placeholders stay idle in the timeline. [PlaylistManager.beginPlayback] must not
     * prepare `https://localhost/queued` (video-overlay handoff).
     */
    @JvmStatic
    fun shouldPrepareOnBeginPlayback(isQueuedPlaceholder: Boolean): Boolean = !isQueuedPlaceholder

    /**
     * [PlaylistPlugin.playTrackById] must switch even while another item is playing.
     * Skip [PlaylistManager.beginPlayback] only when the requested item is already the current
     * playing track.
     */
    @JvmStatic
    fun shouldBeginPlaybackForPlayById(
        alreadyPlaying: Boolean,
        targetIndex: Int,
        currentIndex: Int
    ): Boolean = !(alreadyPlaying && targetIndex == currentIndex)

    /**
     * Where [PlaylistPlugin.playTrackById] should put the head.
     * An explicit position always wins. The same track with no position keeps [currentPositionMs].
     * A different track with no position starts at 0.
     */
    /**
     * Milliseconds when the call included `position`, or null when it was omitted.
     * Omitted must not become a seek to 0.
     */
    @JvmStatic
    fun playTrackByIdExplicitPositionMs(hasPosition: Boolean, positionSeconds: Float): Long? =
        if (hasPosition) (positionSeconds * 1000.0f).toLong() else null

    @JvmStatic
    fun playTrackByIdPositionMs(
        hasPosition: Boolean,
        requestedPositionMs: Long,
        sameTrack: Boolean,
        currentPositionMs: Long,
    ): Long = when {
        hasPosition -> requestedPositionMs
        sameTrack -> currentPositionMs
        else -> 0L
    }

    /** Already playing this track: seek in place and leave playWhenReady alone. */
    @JvmStatic
    fun shouldSeekPlayByIdInPlace(shouldBeginPlayback: Boolean, hasPosition: Boolean): Boolean =
        !shouldBeginPlayback && hasPosition

    /**
     * `replaceItem` of the current track must keep [playWhenReady]. ExoPlayer `isPlaying` is false
     * while BUFFERING after `playTrackById`, so snapshotting `isPlaying` left the swap paused
     * (user had to tap play a second time).
     */
    @JvmStatic
    fun startPausedAfterCurrentReplace(playWhenReady: Boolean): Boolean = !playWhenReady

    /** An item played to its end and the player moved on by itself (not a seek or list change). */
    @JvmStatic
    fun isNaturalItemEnd(transitionReason: Int): Boolean =
        transitionReason == Player.MEDIA_ITEM_TRANSITION_REASON_AUTO ||
            transitionReason == Player.MEDIA_ITEM_TRANSITION_REASON_REPEAT

    @JvmStatic
    fun shouldSkipAfterError(sequentialErrors: Int, nextAvailable: Boolean): Boolean =
        nextAvailable && sequentialErrors <= MAX_SEQUENTIAL_ERRORS

    /**
     * Typed DRM failures are terminal. ExoPlayer's default load retry (~1–5s backoff) would
     * re-hit `/drm-token` and flood 403s. Do not skip/prepare/retry the same source.
     */
    @JvmStatic
    fun shouldHaltPlaybackForDrmError(discriminator: String?): Boolean =
        discriminator == AudioDrm.ERROR_BLOCKED_BY_STREAM_LIMIT ||
            discriminator == AudioDrm.ERROR_NOT_ENTITLED ||
            discriminator == AudioDrm.ERROR_EXPIRED

    /** First typed terminal DRM error name found in [error]'s cause chain, if any. */
    @JvmStatic
    fun drmDiscriminatorFromCause(error: Throwable?): String? {
        var cause = error
        while (cause != null) {
            if (cause is PlaybackException) {
                when (cause.errorCode) {
                    PlaybackException.ERROR_CODE_DRM_LICENSE_EXPIRED,
                    PlaybackException.ERROR_CODE_DRM_SYSTEM_ERROR,
                    -> return AudioDrm.ERROR_EXPIRED
                }
            }
            val message = cause.message
            if (shouldHaltPlaybackForDrmError(message)) {
                return message
            }
            if (messageLooksExpired(message)) {
                return AudioDrm.ERROR_EXPIRED
            }
            cause = cause.cause
        }
        return null
    }

    private fun messageLooksExpired(message: String?): Boolean {
        if (message == null) {
            return false
        }
        val upper = message.uppercase()
        return upper.contains("ERROR_KEY_EXPIRED") ||
            upper.contains("KEY_EXPIRED") ||
            upper.contains("ERROR_DRM_NO_LICENSE") ||
            upper.contains("DRM_NO_LICENSE")
    }

    /**
     * PlaylistCore assumed the user had pressed play for every item after the first, so it kept
     * playing after skipping a broken item unless the failure hit the auto-buffered first item.
     */
    @JvmStatic
    fun playWhenReadyAfterErrorSkip(playWhenReady: Boolean, failedIndex: Int): Boolean =
        playWhenReady || failedIndex > 0

    /** Media3 ignores play on an idle or ended player; it must be prepared or rewound first. */
    @JvmStatic
    fun needsPrepareBeforePlay(playbackState: Int): Boolean = playbackState == Player.STATE_IDLE

    @JvmStatic
    fun needsRewindBeforePlay(playbackState: Int): Boolean = playbackState == Player.STATE_ENDED

    /**
     * `resetStreamOnPause`: resume a paused live stream at the live edge instead of where it paused.
     * VOD streams (`isStream` HLS lectures) are not live and keep their position.
     */
    @JvmStatic
    fun shouldJumpToLiveEdge(resetStreamOnPause: Boolean, isStream: Boolean, isLive: Boolean): Boolean =
        resetStreamOnPause && isStream && isLive
}
