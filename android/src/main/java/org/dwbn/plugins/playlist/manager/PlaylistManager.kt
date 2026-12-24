package org.dwbn.plugins.playlist.manager

import android.app.Application
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.annotation.FloatRange
import androidx.annotation.IntRange
import androidx.annotation.OptIn
import androidx.media3.common.MediaItem
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import com.getcapacitor.JSObject
import org.dwbn.plugins.playlist.AudioDrm
import org.dwbn.plugins.playlist.AudioDrmSession
import org.dwbn.plugins.playlist.AudioMediaItemFactory
import org.dwbn.plugins.playlist.AudioOffline
import org.dwbn.plugins.playlist.AudioOfflineProvider
import org.dwbn.plugins.playlist.offline.OfflineDownloads
import org.dwbn.plugins.playlist.PlaylistItemOptions
import org.dwbn.plugins.playlist.RmxAudioPlayer
import org.dwbn.plugins.playlist.TrackRemovalItem
import org.dwbn.plugins.playlist.data.AudioTrack
import org.dwbn.plugins.playlist.playlist.AudioPlaylistHandler
import org.dwbn.plugins.playlist.handoff.VideoPlayerBridge
import org.dwbn.plugins.playlist.service.MediaNotificationPolicy
import org.dwbn.plugins.playlist.service.MediaService
import java.lang.ref.WeakReference
import java.util.ArrayList
import java.util.concurrent.ConcurrentHashMap

@OptIn(UnstableApi::class)
class PlaylistManager(private val application: Application) {
    private val audioTracks: MutableList<AudioTrack> = ArrayList()
    private var volumeLeft = 1.0f
    private var volumeRight = 1.0f
    private var playbackSpeed = 1.0f
    var loop = false
        set(value) {
            field = value
            applyPlayerSettings()
        }
    var isShouldStopPlaylist = false
    var currentErrorTrack: AudioTrack? = null

    /** When true, MediaService stays in foreground during native video (Android 17 AudioHardening). */
    var videoHandoffForegroundRetain = false
    var mediaServiceInForeground = false

    var resetStreamOnPause = true
    var options: Options = Options(application.baseContext)
        set(value) {
            field = value
            mediaServiceRef.get()?.applyNotificationIcon()
        }
    private var mediaControlsListener = WeakReference<MediaControlsListener?>(null)
    private var playbackStatusListener = WeakReference<RmxAudioPlayer?>(null)

    private var player: ExoPlayer? = null
    private var mediaServiceRef = WeakReference<MediaService?>(null)
    private var handlerInstance: AudioPlaylistHandler? = null
    private var seeking = false
    private var sequentialErrors = 0
    private var rmxPlaybackState = RmxPlaybackState.STOPPED
    private var pendingBeginPlayback: PendingBegin? = null
    private val drmSessions = ConcurrentHashMap<String, AudioDrmSession>()
    private var startedDrmKey: String? = null
    @Volatile
    var drmPlaybackHalted = false
        private set
    var drmErrorListener: ((trackId: String?, error: String) -> Unit)? = null

    /** Delivery URI of a download; resolved lazily so streaming never touches the engine. */
    var offlineUriResolver: (String) -> String? = { id -> OfflineDownloads.get(application).requestUri(id) }

    /** Protected downloads need an offline licence session; clear HLS does not. */
    var offlineIsProtected: (String) -> Boolean = { id -> OfflineDownloads.get(application).isProtected(id) }

    private data class PendingBegin(val seekPosition: Long, val startPaused: Boolean)

    var currentPosition: Int = INVALID_POSITION

    val currentItem: AudioTrack?
        get() {
            val index = player?.currentMediaItemIndex ?: currentPosition
            return if (index in audioTracks.indices) audioTracks[index] else null
        }

    val isPlaying: Boolean
        get() = player?.isPlaying == true

    val playlistHandler: AudioPlaylistHandler?
        get() {
            if (handlerInstance == null) {
                handlerInstance = AudioPlaylistHandler(application, this)
            }
            return handlerInstance
        }

    fun setOnErrorListener(listener: RmxAudioPlayer?) {
        playbackStatusListener = WeakReference(listener)
    }

    fun setMediaControlsListener(listener: MediaControlsListener?) {
        mediaControlsListener = WeakReference(listener)
    }

    fun setPlaybackStatusListener(listener: RmxAudioPlayer?) {
        playbackStatusListener = WeakReference(listener)
    }

    @Suppress("UNUSED_PARAMETER")
    fun setId(id: Int) {
        // PlaylistCore required a playlist id; Media3 stack does not use it.
    }

    fun attachPlayer(exoPlayer: ExoPlayer) {
        player = exoPlayer
        if (audioTracks.isNotEmpty()) {
            reopenMissingDrmSessions(audioTracks)
            exoPlayer.setMediaItems(audioTracks.map { mediaItemFor(it) })
            if (currentPosition in audioTracks.indices) {
                exoPlayer.seekTo(currentPosition, 0)
            }
            startCurrentDrmSession()
        }
        applyPlayerSettings()
        exoPlayer.addListener(playerListener)
        playbackStatusListener.get()?.onPlayerAttached(exoPlayer)
        pendingBeginPlayback?.let { pending ->
            pendingBeginPlayback = null
            beginPlaybackAt(pending.seekPosition, pending.startPaused)
        }
    }

    fun detachPlayer() {
        player?.removeListener(playerListener)
        playbackStatusListener.get()?.onPlayerDetached()
        releaseAllDrmSessions()
        player = null
    }

    fun attachService(service: MediaService) {
        mediaServiceRef = WeakReference(service)
    }

    /**
     * Tears down the foreground service and its notification. `SHOW_NOTIFICATION_FOR_IDLE_PLAYER_ALWAYS`
     * means Media3 never auto-hides the notification on idle, so without this call, [PlaylistPlugin]'s
     * `release()` (a definitive "done with playback" signal, unlike a mid-session `clearAllItems()`
     * that's about to load a new queue) left the "now playing" notification stuck forever (55-5
     * deferred this to 55.6, but nothing ever called it).
     */
    fun endForeground() {
        mediaServiceRef.get()?.endForeground(true)
    }

    fun getPlayer(): ExoPlayer? = player

    fun isVideoHandoffPrewarmActive(): Boolean = videoHandoffForegroundRetain

    fun getCurrentPlaybackState(): RmxPlaybackState = rmxPlaybackState

    /**
     * Flips between PLAYING and STALLED (issue #143's position-freeze detector, driven by
     * [org.dwbn.plugins.playlist.RmxAudioPlayer]'s position ticker). A no-op outside those two
     * states so it can never clobber PAUSED/STOPPED/ERROR/etc.
     */
    fun notifyStalled(stalled: Boolean) {
        if (stalled && rmxPlaybackState == RmxPlaybackState.PLAYING) {
            rmxPlaybackState = RmxPlaybackState.STALLED
        } else if (!stalled && rmxPlaybackState == RmxPlaybackState.STALLED) {
            rmxPlaybackState = RmxPlaybackState.PLAYING
        }
    }

    fun getCurrentProgress(): PlaybackProgress? {
        val exoPlayer = player ?: return null
        val duration = exoPlayer.duration.coerceAtLeast(0)
        val position = exoPlayer.currentPosition.coerceAtLeast(0)
        val buffered = if (duration > 0) {
            ((exoPlayer.bufferedPosition.toFloat() / duration) * 100f).toInt().coerceIn(0, 100)
        } else {
            0
        }
        val bufferedFloat = if (duration > 0) {
            (exoPlayer.bufferedPosition.toFloat() / duration).coerceIn(0f, 1f)
        } else {
            0f
        }
        return PlaybackProgress(position, duration, buffered, bufferedFloat)
    }

    val isNextAvailable: Boolean
        get() = PlaylistPlaybackPolicy.nextAvailable(
            player?.currentMediaItemIndex ?: currentPosition,
            audioTracks.size,
            loop
        )

    val isPreviousAvailable: Boolean
        get() = PlaylistPlaybackPolicy.previousAvailable(
            player?.currentMediaItemIndex ?: currentPosition,
            loop,
            audioTracks.size
        )

    fun invokeNext() {
        playlistHandler?.next()
    }

    fun invokePrevious() {
        playlistHandler?.previous()
    }

    fun skipToNext() {
        val exoPlayer = player ?: return
        if (!isNextAvailable) {
            return
        }
        val fromIndex = exoPlayer.currentMediaItemIndex
        // Snapshot the position being left so a later skip back within this session resumes
        // correctly instead of restarting the track from its queue-build-time position.
        audioTracks.getOrNull(fromIndex)?.startPositionMs = exoPlayer.currentPosition
        val targetIndex = PlaylistPlaybackPolicy.nextSkipIndex(fromIndex, audioTracks.size, loop)
        val targetPositionMs = audioTracks.getOrNull(targetIndex)?.startPositionMs ?: 0
        exoPlayer.seekTo(targetIndex, targetPositionMs)
        notifySkipForward(fromIndex)
    }

    fun skipToPrevious() {
        val exoPlayer = player ?: return
        if (!isPreviousAvailable) {
            return
        }
        val fromIndex = exoPlayer.currentMediaItemIndex
        audioTracks.getOrNull(fromIndex)?.startPositionMs = exoPlayer.currentPosition
        val targetIndex = PlaylistPlaybackPolicy.previousSkipIndex(fromIndex, audioTracks.size, loop)
        val targetPositionMs = audioTracks.getOrNull(targetIndex)?.startPositionMs ?: 0
        exoPlayer.seekTo(targetIndex, targetPositionMs)
        notifySkipBack(fromIndex)
    }

    /**
     * Looks up the DRM session manager for [mediaItem] by `mediaId`. Captures the map value so a
     * released field cannot NPE; missing/released items return null and the player uses
     * `DRM_UNSUPPORTED`.
     */
    fun drmSessionManagerFor(mediaItem: MediaItem): DrmSessionManager? {
        val session = drmSessions[mediaItem.mediaId] ?: return null
        return session.drmSessionManager
    }

    fun drmSessionManagerProvider(): DrmSessionManagerProvider {
        return DrmSessionManagerProvider { mediaItem ->
            val manager = drmSessionManagerFor(mediaItem)
            manager ?: DrmSessionManager.DRM_UNSUPPORTED
        }
    }

    fun setAllItems(items: List<AudioTrack>?, options: PlaylistItemOptions): String? {
        val incoming = items.orEmpty()
        val (failure, opened) = openNewSessions(incoming)
        if (failure != null) {
            return failure
        }

        val seekStart = when {
            options.playFromPosition >= 0 -> options.playFromPosition
            options.retainPosition -> getCurrentProgress()?.position ?: 0
            else -> 0
        }

        clearItems()
        drmSessions.putAll(opened)
        audioTracks.addAll(incoming)
        currentPosition = 0

        options.playFromId?.let { trackId ->
            val position = findTrackPosition(trackId)
            if (position != INVALID_POSITION) {
                currentPosition = position
            }
        }

        // Timeline always mirrors audioTracks; a queued placeholder is only kept idle (never loaded).
        val current = audioTracks.getOrNull(currentPosition)
        if (current != null && isQueuedPlaceholder(current)) {
            player?.stop()
            player?.setMediaItems(audioTracks.map { mediaItemFor(it) }, currentPosition, seekStart)
            mediaServiceRef.get()?.refreshSkipAvailability()
            return null
        }

        player?.setMediaItems(audioTracks.map { mediaItemFor(it) })
        beginPlayback(seekStart, options.startPaused)
        mediaServiceRef.get()?.refreshSkipAvailability()
        return null
    }

    fun addItem(item: AudioTrack?, index: Int = -1): String? {
        if (item == null) {
            return null
        }
        val trackId = item.trackId
        if (!trackId.isNullOrEmpty() && findTrackPosition(trackId) >= 0) {
            return null
        }
        val (failure, opened) = openNewSessions(listOf(item))
        if (failure != null) {
            return failure
        }
        drmSessions.putAll(opened)

        val countBefore = audioTracks.size
        val insertIndex = if (index >= 0) {
            index.coerceIn(0, audioTracks.size)
        } else {
            audioTracks.size
        }

        if (insertIndex >= audioTracks.size) {
            audioTracks.add(item)
            player?.addMediaItem(mediaItemFor(item))
        } else {
            audioTracks.add(insertIndex, item)
            player?.addMediaItem(insertIndex, mediaItemFor(item))
            if (currentPosition >= insertIndex && currentPosition != INVALID_POSITION) {
                currentPosition++
            }
        }

        applyPlayerSettings()
        if (countBefore == 0) {
            currentPosition = 0
            beginPlayback(1, true)
        } else {
            playlistHandler?.updateMediaControls()
        }
        return null
    }

    fun moveItem(from: Int, to: Int): Boolean {
        if (from < 0 || from >= audioTracks.size || to < 0 || to >= audioTracks.size) {
            return false
        }
        if (from == to) {
            return true
        }

        val item = audioTracks.removeAt(from)
        audioTracks.add(to, item)
        player?.moveMediaItem(from, to)

        currentPosition = adjustCurrentIndexForMove(currentPosition, from, to, INVALID_POSITION)
        playlistHandler?.updateMediaControls()
        return true
    }

    fun replaceItem(index: Int, itemId: String, replacement: AudioTrack?): Pair<AudioTrack?, String?> {
        if (replacement == null) {
            return Pair(null, null)
        }
        val resolvedIndex = resolveItemPosition(index, itemId)
        if (resolvedIndex < 0 || resolvedIndex >= audioTracks.size) {
            return Pair(null, null)
        }

        val existing = audioTracks[resolvedIndex]
        val resolvedReplacement = mergeReplacementTrackId(existing, replacement)
        val (failure, opened) = openNewSessions(listOf(resolvedReplacement))
        if (failure != null) {
            return Pair(null, failure)
        }

        val isCurrent = existing == currentItem
        val startPaused = PlaylistPlaybackPolicy.startPausedAfterCurrentReplace(
            player?.playWhenReady == true
        )
        val progress = getCurrentProgress()
        val seekPosition: Long = progress?.position ?: 0

        if (isCurrent) {
            player?.pause()
        }

        releaseSession(sessionKey(existing))
        drmSessions.putAll(opened)
        audioTracks[resolvedIndex] = resolvedReplacement

        if (isCurrent && isQueuedPlaceholder(resolvedReplacement)) {
            player?.stop()
        }
        val replacementItem = mediaItemFor(resolvedReplacement)
        if (rebuildSourceOnReplace(existing, resolvedReplacement)) {
            // Media3 updates an equivalent source in place (same URI and DRM config), which keeps
            // the DrmSessionManager of the session released above; its next key request then
            // fails. Add then remove so a new source picks up the new session.
            player?.let { p ->
                p.addMediaItem(resolvedIndex + 1, replacementItem)
                p.removeMediaItem(resolvedIndex)
            }
        } else {
            player?.replaceMediaItem(resolvedIndex, replacementItem)
        }
        if (isQueuedPlaceholder(resolvedReplacement)) {
            return Pair(resolvedReplacement, null)
        }

        if (isCurrent) {
            startedDrmKey = null
            beginPlayback(seekPosition, startPaused)
        } else {
            playlistHandler?.updateMediaControls()
        }

        return Pair(resolvedReplacement, null)
    }

    fun addAllItems(its: List<AudioTrack>?): String? {
        val incoming = its.orEmpty().filter { track ->
            val id = track.trackId
            id.isNullOrEmpty() || findTrackPosition(id) < 0
        }
        if (incoming.isEmpty()) {
            return null
        }
        val (failure, opened) = openNewSessions(incoming)
        if (failure != null) {
            return failure
        }
        drmSessions.putAll(opened)
        val current = currentItem
        incoming.forEach { track ->
            audioTracks.add(track)
            player?.addMediaItem(mediaItemFor(track))
        }
        currentPosition = audioTracks.indexOf(current)
        applyPlayerSettings()
        return null
    }

    fun removeItem(index: Int, itemId: String): AudioTrack? {
        val wasPlaying = isPlaying
        player?.pause()

        var removingCurrent = false
        val current = currentItem
        val progress = getCurrentProgress()
        val seekPosition: Long = progress?.position ?: 0

        val resolvedIndex = resolveItemPosition(index, itemId)
        var foundItem: AudioTrack? = null
        if (resolvedIndex >= 0) {
            foundItem = audioTracks[resolvedIndex]
            if (foundItem == current) {
                removingCurrent = true
            }
            releaseSession(sessionKey(foundItem))
            audioTracks.removeAt(resolvedIndex)
            player?.removeMediaItem(resolvedIndex)
        }

        currentPosition = if (removingCurrent) {
            (player?.currentMediaItemIndex ?: INVALID_POSITION).coerceAtLeast(0)
        } else {
            audioTracks.indexOf(current)
        }

        val seekStart = if (removingCurrent) 0 else seekPosition
        applyPlayerSettings()
        beginPlayback(seekStart, !wasPlaying)
        playlistHandler?.updateMediaControls()
        return foundItem
    }

    fun removeAllItems(its: ArrayList<TrackRemovalItem>): ArrayList<AudioTrack> {
        val removedTracks = ArrayList<AudioTrack>()
        val wasPlaying = isPlaying
        player?.pause()

        var removingCurrent = false
        val current = currentItem
        val progress = getCurrentProgress()
        val seekPosition: Long = progress?.position ?: 0

        val indicesToRemove = its.mapNotNull { item ->
            val resolvedIndex = resolveItemPosition(item.trackIndex, item.trackId)
            if (resolvedIndex >= 0) resolvedIndex else null
        }.distinct().sortedDescending()

        for (resolvedIndex in indicesToRemove) {
            val foundItem = audioTracks[resolvedIndex]
            if (foundItem == current) {
                removingCurrent = true
            }
            removedTracks.add(foundItem)
            releaseSession(sessionKey(foundItem))
            audioTracks.removeAt(resolvedIndex)
            player?.removeMediaItem(resolvedIndex)
        }

        currentPosition = if (removingCurrent) {
            (player?.currentMediaItemIndex ?: INVALID_POSITION).coerceAtLeast(0)
        } else {
            audioTracks.indexOf(current)
        }

        val seekStart = if (removingCurrent) 0 else seekPosition
        applyPlayerSettings()
        beginPlayback(seekStart, !wasPlaying)
        return removedTracks
    }

    fun clearItems() {
        player?.stop()
        player?.clearMediaItems()
        audioTracks.clear()
        currentPosition = INVALID_POSITION
        sequentialErrors = 0
        drmPlaybackHalted = false
        rmxPlaybackState = RmxPlaybackState.STOPPED
        releaseAllDrmSessions()
    }

    fun getAllItems(): List<AudioTrack> = audioTracks.toList()

    private fun resolveItemPosition(trackIndex: Int, trackId: String): Int {
        return when {
            trackIndex in audioTracks.indices -> trackIndex
            trackId.isNotEmpty() -> findTrackPosition(trackId)
            else -> INVALID_POSITION
        }
    }

    internal fun findTrackPosition(trackId: String): Int =
        audioTracks.indexOfFirst { it.trackId == trackId }

    fun getVolumeLeft(): Float = volumeLeft

    fun getVolumeRight(): Float = volumeRight

    fun setVolume(
        @FloatRange(from = 0.0, to = 1.0) left: Float,
        @FloatRange(from = 0.0, to = 1.0) right: Float
    ) {
        volumeLeft = left
        volumeRight = right
        player?.volume = (left + right) / 2f
    }

    fun getPlaybackSpeed(): Float = playbackSpeed

    fun setPlaybackSpeed(@FloatRange(from = 0.0625, to = 16.0) speed: Float) {
        val validSpeed = speed.coerceIn(0.0625f, 16.0f)
        playbackSpeed = validSpeed
        player?.setPlaybackSpeed(validSpeed)
    }

    fun beginPlayback(@IntRange(from = 0) seekPosition: Long, startPaused: Boolean) {
        if (audioTracks.isEmpty()) {
            return
        }
        beginPlaybackAt(seekPosition, startPaused)
    }

    fun beginPlaybackAt(@IntRange(from = 0) seekPosition: Long, startPaused: Boolean) {
        if (audioTracks.isEmpty()) {
            return
        }
        drmPlaybackHalted = false
        try {
            ensureServiceStarted()
            val index = currentPosition.coerceIn(0, audioTracks.size - 1)
            if (!PlaylistPlaybackPolicy.shouldPrepareOnBeginPlayback(isQueuedPlaceholder(audioTracks[index]))) {
                ensureForeground()
                return
            }
            val exoPlayer = player
            if (exoPlayer == null) {
                pendingBeginPlayback = PendingBegin(seekPosition, startPaused)
                return
            }
            // Snapshot the position of whatever track is being switched away from — covers the
            // JS "tap a different playlist item" path (playTrackById), not just native skip, so a
            // later native skip back to that track resumes correctly regardless of how it was left.
            val fromIndex = exoPlayer.currentMediaItemIndex
            if (fromIndex != index) {
                audioTracks.getOrNull(fromIndex)?.startPositionMs = exoPlayer.currentPosition
            }
            currentPosition = index
            if (blockIfOfflineExpired(audioTracks[index])) {
                return
            }
            exoPlayer.repeatMode = PlaylistPlaybackPolicy.repeatMode(loop, audioTracks.size)
            exoPlayer.seekTo(index, seekPosition)
            exoPlayer.prepare()
            exoPlayer.playWhenReady = !startPaused && !videoHandoffForegroundRetain
            applyPlayerSettings()
            startCurrentDrmSession()
            if (MediaNotificationPolicy.shouldRequestLegacyAudioFocus()) {
                // Media3 handleAudioFocus owns pause/resume; do not call AudioManager.requestAudioFocus.
            }
            ensureForeground()
        } catch (e: IllegalStateException) {
            Log.w(TAG, "beginPlayback: cannot start MediaService while backgrounded: ${e.message}")
        } catch (e: Exception) {
            Log.w(TAG, "beginPlayback: ${e.message}")
        }
    }

    fun ensureServiceStarted() {
        if (!MediaNotificationPolicy.shouldStartForegroundService(MediaService.instance != null)) {
            return
        }
        val intent = Intent(application, MediaService::class.java)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                application.startForegroundService(intent)
            } else {
                application.startService(intent)
            }
        } catch (e: IllegalStateException) {
            Log.w(TAG, "ensureServiceStarted: ${e.message}")
        }
    }

    fun ensureForeground() {
        // Media3 MediaSessionService owns FGS; do not startForeground in parallel.
        mediaServiceRef.get()?.promoteToForeground()
    }

    fun updateForegroundNotification() {
        mediaServiceRef.get()?.updateForegroundNotification()
    }

    private fun applyPlayerSettings() {
        player?.let { exoPlayer ->
            exoPlayer.volume = (volumeLeft + volumeRight) / 2f
            exoPlayer.setPlaybackSpeed(playbackSpeed)
            exoPlayer.repeatMode = PlaylistPlaybackPolicy.repeatMode(loop, audioTracks.size)
        }
    }

    private fun notifySkipForward(fromIndex: Int) {
        val listener = mediaControlsListener.get()
        val item = if (fromIndex in audioTracks.indices) audioTracks[fromIndex] else currentItem
        listener?.onNext(item, fromIndex)
    }

    private fun notifySkipBack(fromIndex: Int) {
        val listener = mediaControlsListener.get()
        val item = if (fromIndex in audioTracks.indices) audioTracks[fromIndex] else currentItem
        listener?.onPrevious(item, fromIndex)
    }

    private val playerListener = object : Player.Listener {
        override fun onPlaybackStateChanged(playbackState: Int) {
            rmxPlaybackState = mapPlaybackState(playbackState)
            playbackStatusListener.get()?.onNativePlaybackStateChanged(rmxPlaybackState)
            if (playbackState == Player.STATE_ENDED) {
                handleItemEnded()
            }
        }

        override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
            MediaNotificationPolicy.applyRetainPlayWhenReadyGuard(
                playWhenReady,
                videoHandoffForegroundRetain,
                VideoPlayerBridge.hasActivePlayer()
            ) {
                player?.playWhenReady = false
            }
            reportPlayStateToDrmSession()
        }

        override fun onIsPlayingChanged(isPlaying: Boolean) {
            if (isPlaying) {
                sequentialErrors = 0
                rmxPlaybackState = RmxPlaybackState.PLAYING
            } else if (player?.playbackState == Player.STATE_READY) {
                rmxPlaybackState = RmxPlaybackState.PAUSED
            }
            playbackStatusListener.get()?.onNativePlaybackStateChanged(rmxPlaybackState)
        }

        override fun onMediaItemTransition(mediaItem: MediaItem?, reason: Int) {
            val previousIndex = currentPosition
            currentPosition = player?.currentMediaItemIndex ?: currentPosition
            if (PlaylistPlaybackPolicy.isNaturalItemEnd(reason) && previousIndex in audioTracks.indices) {
                notifyItemCompleted(
                    audioTracks[previousIndex],
                    PlaylistPlaybackPolicy.nextAvailable(previousIndex, audioTracks.size, loop)
                )
            }
            playbackStatusListener.get()?.onNativeTrackChanged(
                currentItem,
                isNextAvailable,
                isPreviousAvailable
            )
            startCurrentDrmSession()
            mediaServiceRef.get()?.refreshSkipAvailability()
        }

        override fun onPositionDiscontinuity(
            oldPosition: Player.PositionInfo,
            newPosition: Player.PositionInfo,
            reason: Int
        ) {
            if (reason == Player.DISCONTINUITY_REASON_SEEK) {
                seeking = true
                rmxPlaybackState = RmxPlaybackState.SEEKING
                playbackStatusListener.get()?.onNativePlaybackStateChanged(rmxPlaybackState)
            }
        }

        override fun onPlayerError(error: androidx.media3.common.PlaybackException) {
            currentErrorTrack = currentItem
            rmxPlaybackState = RmxPlaybackState.ERROR
            val discriminator = PlaylistPlaybackPolicy.drmDiscriminatorFromCause(error)
            if (discriminator != null && PlaylistPlaybackPolicy.shouldHaltPlaybackForDrmError(discriminator)) {
                haltAfterDrmError()
                currentItem?.let { drmErrorListener?.invoke(it.trackId, discriminator) }
                return
            }
            if (drmPlaybackHalted) {
                return
            }
            playbackStatusListener.get()?.onNativePlayerError(error)
            skipFailedItem()
        }
    }

    /** PlaylistCore moved past a failing item (up to [PlaylistPlaybackPolicy.MAX_SEQUENTIAL_ERRORS] in a row). */
    private fun skipFailedItem() {
        if (drmPlaybackHalted) {
            return
        }
        val exoPlayer = player ?: return
        sequentialErrors++
        val failedIndex = exoPlayer.currentMediaItemIndex
        val hasNext = PlaylistPlaybackPolicy.nextAvailable(failedIndex, audioTracks.size, loop)
        if (!PlaylistPlaybackPolicy.shouldSkipAfterError(sequentialErrors, hasNext)) {
            return
        }
        val resume = PlaylistPlaybackPolicy.playWhenReadyAfterErrorSkip(exoPlayer.playWhenReady, failedIndex)
        val targetIndex = PlaylistPlaybackPolicy.errorSkipWindowIndex(failedIndex, audioTracks.size)
        exoPlayer.seekTo(targetIndex, 0)
        exoPlayer.prepare()
        exoPlayer.playWhenReady = resume && !videoHandoffForegroundRetain
    }

    /** Former PlaylistCore order on a natural item end: COMPLETED, PLAYLIST_COMPLETED when last, then STOPPED. */
    private fun notifyItemCompleted(track: AudioTrack, nextAvailable: Boolean) {
        playbackStatusListener.get()?.onNativeItemCompleted(track, nextAvailable)
    }

    private fun mapPlaybackState(playbackState: Int): RmxPlaybackState {
        return when (playbackState) {
            Player.STATE_IDLE -> RmxPlaybackState.STOPPED
            Player.STATE_BUFFERING -> {
                if (player?.isPlaying == true) RmxPlaybackState.PLAYING else RmxPlaybackState.PREPARING
            }
            Player.STATE_READY -> {
                if (seeking) {
                    seeking = false
                    if (player?.isPlaying == true) RmxPlaybackState.PLAYING else RmxPlaybackState.PAUSED
                } else if (player?.isPlaying == true) {
                    RmxPlaybackState.PLAYING
                } else {
                    RmxPlaybackState.PAUSED
                }
            }
            Player.STATE_ENDED -> RmxPlaybackState.STOPPED
            else -> RmxPlaybackState.PREPARING
        }
    }

    private fun handleItemEnded() {
        val track = currentItem
        val nextAvailable = isNextAvailable
        track?.let { notifyItemCompleted(it, nextAvailable) }
        if (!nextAvailable) {
            playbackStatusListener.get()?.onNativePlaylistCompleted()
        }
    }

    companion object {
        const val INVALID_POSITION = -1

        /** Mirrors `QUEUED_TRACK_URL` in `src/Constants.ts`: kept idle in the timeline, never loaded. */
        const val QUEUED_TRACK_URL = "https://localhost/queued"
        private const val TAG = "PlaylistManager"

        @JvmStatic
        fun adjustCurrentIndexForMove(currentIndex: Int, from: Int, to: Int, invalidPosition: Int): Int {
            if (currentIndex == invalidPosition) {
                return currentIndex
            }
            if (from == currentIndex) {
                return to
            }
            val mid = if (from < currentIndex) currentIndex - 1 else currentIndex
            return if (mid >= to) mid + 1 else mid
        }

        /** DRM sessions are per item, so a DRM replacement needs a fresh media source. */
        @JvmStatic
        fun rebuildSourceOnReplace(existing: AudioTrack, replacement: AudioTrack): Boolean =
            existing.drm != null || replacement.drm != null ||
                existing.downloadId != null || replacement.downloadId != null

        @JvmStatic
        fun mergeReplacementTrackId(existing: AudioTrack, replacement: AudioTrack): AudioTrack {
            val replacementConfig = replacement.toDict()
            if (replacement.trackId.isNullOrEmpty() && existing.trackId != null) {
                replacementConfig.put("trackId", existing.trackId)
            }
            return AudioTrack(replacementConfig)
        }
    }

    private fun isQueuedPlaceholder(track: AudioTrack): Boolean =
        track.mediaUrl == QUEUED_TRACK_URL

    private fun mediaItemFor(track: AudioTrack): MediaItem {
        val downloadId = track.downloadId
        if (downloadId != null) {
            val uri = try {
                offlineUriResolver(downloadId)
            } catch (e: Exception) {
                Log.w(TAG, "offline uri unavailable: ${e.javaClass.simpleName}")
                null
            } ?: track.mediaUrl
            return AudioMediaItemFactory.fromOfflineTrack(track, uri, drmSessions[sessionKey(track)])
        }
        return AudioMediaItemFactory.fromAudioTrack(track, drmSessions[sessionKey(track)])
    }

    /** Items with a licence session to open: streaming DRM or a protected offline download. */
    private fun needsSession(track: AudioTrack?): Boolean {
        if (track == null) {
            return false
        }
        if (track.drm != null) {
            return true
        }
        val downloadId = track.downloadId ?: return false
        return offlineIsProtected(downloadId)
    }

    /**
     * Offline items with an expired licence never play: emit the existing DRM `expired` error and
     * halt, exactly like a streaming `expired` result.
     */
    private fun blockIfOfflineExpired(track: AudioTrack?): Boolean {
        val downloadId = track?.downloadId ?: return false
        if (!offlineIsProtected(downloadId)) {
            return false
        }
        val provider = AudioOffline.getProvider() ?: return false
        if (AudioOffline.stateOf(provider, downloadId) != AudioOfflineProvider.STATE_EXPIRED) {
            return false
        }
        haltAfterDrmError()
        drmErrorListener?.invoke(track.trackId, AudioDrm.ERROR_EXPIRED)
        return true
    }

    private fun sessionKey(track: AudioTrack): String =
        track.trackId ?: "audio-${track.id}"

    private fun drmObject(track: AudioTrack): JSObject? {
        val drm = track.drm ?: return null
        return try {
            JSObject.fromJSONObject(drm)
        } catch (_: Exception) {
            try {
                JSObject(drm.toString())
            } catch (_: Exception) {
                null
            }
        }
    }

    /**
     * Open sessions for drm items. Does not mutate the live map until the caller merges.
     * If any item cannot open, collected sessions are released and the failure code is returned.
     */
    private fun openNewSessions(tracks: List<AudioTrack>): Pair<String?, Map<String, AudioDrmSession>> {
        val opened = LinkedHashMap<String, AudioDrmSession>()
        for (track in tracks) {
            val downloadId = track.downloadId
            if (downloadId != null) {
                if (!offlineIsProtected(downloadId)) {
                    continue
                }
                val provider = AudioOffline.getProvider()
                if (provider == null) {
                    releaseOpened(opened)
                    return Pair(AudioDrm.CODE_NO_PROVIDER, emptyMap())
                }
                if (AudioOffline.stateOf(provider, downloadId) == AudioOfflineProvider.STATE_EXPIRED) {
                    continue // refused at play time with the `expired` error
                }
                val offline = AudioOffline.openOffline(downloadId)
                if (offline.failureCode != null) {
                    releaseOpened(opened)
                    return Pair(offline.failureCode, emptyMap())
                }
                offline.session?.let { opened[sessionKey(track)] = it }
                continue
            }
            val drm = drmObject(track) ?: continue
            val attempt = AudioDrm.open(drm) { error ->
                if (PlaylistPlaybackPolicy.shouldHaltPlaybackForDrmError(error)) {
                    haltAfterDrmError()
                }
                drmErrorListener?.invoke(track.trackId, error)
            }
            if (attempt.failureCode != null) {
                releaseOpened(opened)
                return Pair(attempt.failureCode, emptyMap())
            }
            attempt.session?.let { opened[sessionKey(track)] = it }
        }
        return Pair(null, opened)
    }

    private fun releaseOpened(opened: Map<String, AudioDrmSession>) {
        opened.values.forEach { session ->
            try {
                session.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun reopenMissingDrmSessions(tracks: List<AudioTrack>) {
        if (drmPlaybackHalted) {
            return
        }
        val missing = tracks.filter { needsSession(it) && !drmSessions.containsKey(sessionKey(it)) }
        if (missing.isEmpty()) {
            return
        }
        val (failure, opened) = openNewSessions(missing)
        if (failure == null) {
            drmSessions.putAll(opened)
        } else {
            missing.forEach { track ->
                drmErrorListener?.invoke(track.trackId, AudioDrm.ERROR_UNKNOWN)
            }
        }
    }

    private fun haltAfterDrmError() {
        if (drmPlaybackHalted) {
            return
        }
        drmPlaybackHalted = true
        rmxPlaybackState = RmxPlaybackState.ERROR
        val exoPlayer = player ?: return
        val apply = Runnable {
            if (player !== exoPlayer) {
                return@Runnable
            }
            exoPlayer.playWhenReady = false
            exoPlayer.stop()
        }
        if (Looper.myLooper() == exoPlayer.applicationLooper) {
            apply.run()
        } else {
            Handler(exoPlayer.applicationLooper).post(apply)
        }
    }

    private fun startCurrentDrmSession() {
        if (drmPlaybackHalted) {
            return
        }
        val index = player?.currentMediaItemIndex?.takeIf { it in audioTracks.indices }
            ?: currentPosition
        val item = audioTracks.getOrNull(index)
        val newKey = if (needsSession(item)) sessionKey(item!!) else null
        if (startedDrmKey != null && startedDrmKey != newKey) {
            releaseSession(startedDrmKey!!)
        }
        startedDrmKey = newKey
        if (newKey == null || item == null) {
            return
        }
        if (blockIfOfflineExpired(item)) {
            return
        }
        var session = drmSessions[newKey]
        if (session == null) {
            val (failure, opened) = openNewSessions(listOf(item))
            if (failure == null) {
                drmSessions.putAll(opened)
                session = opened[newKey]
            } else {
                drmErrorListener?.invoke(item.trackId, AudioDrm.ERROR_UNKNOWN)
            }
        }
        session?.start()
        reportPlayStateToDrmSession()
    }

    private fun reportPlayStateToDrmSession() {
        val exoPlayer = player ?: return
        startedDrmKey?.let { drmSessions[it] }?.setPlaying(exoPlayer.playWhenReady)
    }

    private fun releaseSession(key: String) {
        drmSessions.remove(key)?.let { session ->
            try {
                session.release()
            } catch (_: Exception) {
            }
        }
        if (startedDrmKey == key) {
            startedDrmKey = null
        }
    }

    private fun releaseAllDrmSessions() {
        drmSessions.values.forEach { session ->
            try {
                session.release()
            } catch (_: Exception) {
            }
        }
        drmSessions.clear()
        startedDrmKey = null
    }
}
