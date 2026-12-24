//  Converted to Swift 5.3 by Swiftify v5.3.19197 - https://swiftify.com/
//
// RmxAudioPlayer.swift
// Music Controls Capacitor Plugin
//
// Created by Juan Gonzalez on 12/16/16.
//


import AVFoundation
import Capacitor
import MediaPlayer
import UIKit

enum RmxAudioPlayerError: Error, LocalizedError {
    case indexOutOfBounds
    case playlistEmpty
    case trackIdNotFound
    case indexOutOfPlaylistBounds
    case queueEmpty
    case indexNotFound
    case trackNotFoundById(String)
    case queueMutationFailed(String)

    var errorDescription: String? {
        switch self {
        case .indexOutOfBounds:
            return "Provided index is out of bounds"
        case .playlistEmpty:
            return "The playlist is empty!"
        case .trackIdNotFound:
            return "Track ID not found"
        case .indexOutOfPlaylistBounds:
            return "Index out of Playlist bounds"
        case .queueEmpty:
            return "Queue is Empty"
        case .indexNotFound:
            return "Index not found"
        case .trackNotFoundById(let id):
            return "Could not find track by id" + id
        case .queueMutationFailed(let detail):
            return "Native playlist queue update failed: " + detail
        }
    }
}

final class RmxAudioPlayer: NSObject {

    var statusUpdater: StatusUpdater? = nil

    private var playbackTimeObserver: Any?
    private var kvoObserversRegistered = false
    private var wasPlayingInterrupted = false
    private var commandCenterRegistered = false
    private var resetStreamOnPause = false
    private var isStalled = false
    private var stallTimeoutMs: Double = 10_000
    // Issue #143 parity backstop for executePeriodicUpdate: position-freeze polling, in case
    // AVPlayerItemPlaybackStalledNotification never fires while playback is genuinely frozen
    // (mirrors Android's ExoPlayer-specific gap). nil means "no baseline yet".
    private var lastProgressPositionMs: Double?
    private var lastProgressObservedAtMs: Double?
    private var updatedNowPlayingInfo: [String : Any]?
    private let nowPlayingInfoQueue = DispatchQueue(label: "RMXAudioPlayerNowPlayingQueue")
    private let coverArtworkCache = NSCache<NSURL, MPMediaItemArtwork>()
    private var isReplacingItems = false
    var isWaitingToStartPlayback = false
    private var loop = false
    private var isWebViewActive = true

    let avQueuePlayer = AVBidirectionalQueuePlayer(items: [])

    private var lastTrackId: String? = nil
    private var lastRate: Float? = nil
    override init() {
        super.init()

        activateAudioSession()
        observeLifeCycle()
    }

    deinit {
        releaseResources()
    }

    func setOptions(_ options: [String:Any]) {
        print("RmxAudioPlayer.execute=setOptions, \(options)")
        resetStreamOnPause = (options["resetStreamOnPause"] as? NSNumber)?.boolValue ?? false
        // Unlike the booleans above, a missing key here must keep the last value (or the 10s
        // default), not fall back to 0 — that would misfire the stall detector immediately.
        stallTimeoutMs = (options["stallTimeoutMs"] as? NSNumber)?.doubleValue ?? stallTimeoutMs
    }

    func initialize() {
        print("RmxAudioPlayer.execute=initialize")

        avQueuePlayer.actionAtItemEnd = .advance
        // Guard against duplicate KVO registration (e.g. called more than once without a
        // matching releaseResources() between calls — would otherwise crash with an
        // "Cannot remove observer" or duplicate-key exception).
        if !kvoObserversRegistered {
            avQueuePlayer.addObserver(self, forKeyPath: "currentItem", options: .new, context: nil)
            avQueuePlayer.addObserver(self, forKeyPath: "rate", options: .new, context: nil)
            avQueuePlayer.addObserver(self, forKeyPath: "timeControlStatus", options: .new, context: nil)
            kvoObserversRegistered = true
        }

        installPlaybackTimeObserverIfNeeded()

        onStatus(.rmxstatus_REGISTER, trackId: "INIT", param: nil)
    }

    /// Re-arms the periodic time observer if it is not already installed.
    /// Safe to call multiple times; no-ops when an observer is already active.
    /// Must be called on the main thread.
    private func installPlaybackTimeObserverIfNeeded() {
        guard playbackTimeObserver == nil else { return }
        let interval = CMTimeMakeWithSeconds(Float64(1.0), preferredTimescale: Int32(Double(NSEC_PER_SEC)))
        playbackTimeObserver = avQueuePlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main, using: { [weak self] time in
            self?.executePeriodicUpdate(time)
        })
    }

    func setPlaylistItems(_ items: [AudioTrack], options: [String:Any]) {
        print("RmxAudioPlayer.execute=setPlaylistItems, \(options), \(items.count)")

        // Re-arm the periodic observer in case it was removed by a prior releaseResources() call.
        installPlaybackTimeObserverIfNeeded()

        var seekToPosition: Float = 0.0
        let retainPosition = options["retainPosition"] != nil ? (options["retainPosition"] as? Bool) ?? false : false
        let playFromPosition = options["playFromPosition"] != nil ? (options["playFromPosition"] as? Float) ?? 0.0 : 0.0

        let playFromId = ((options["playFromId"] != nil) ? options["playFromId"] : nil) as? String

        let startPaused = options["startPaused"] != nil ? (options["startPaused"] as? Bool) ?? false : true

        if playFromPosition > 0.0 {
            seekToPosition = playFromPosition
        }
        else if retainPosition {
            seekToPosition = getTrackCurrentTime(nil)
        }

        // Index needs to come from new tracks, so we find it in 'items'
        let result = findTrackIndex(byId: playFromId, items)
        let idx = (result?["index"] as? NSNumber)?.intValue ?? 0

        setTracks(items, startIndex: idx, startPosition: seekToPosition)
        
        // This will wait for the AVPlayerItemStatusReadyToPlay status change, and then trigger playback.
        isWaitingToStartPlayback = !startPaused
        if isWaitingToStartPlayback {
            print("RmxAudioPlayer[setPlaylistItems] will wait for ready event to begin playback")
        }

        if isWaitingToStartPlayback {
            playCommand(false) // but we will try to preempt it to avoid the button blinking paused.
        }
    }

    func addItem(_ item: AudioTrack) {
        print("RmxAudioPlayer.execute=addItem, \(item)")
        guard !isAlreadyQueued(item) else {
            return
        }

        let tempArr = [item]
        addTracks(tempArr, startPosition: -1)
    }

    func addItem(_ item: AudioTrack, at index: Int) throws {
        print("RmxAudioPlayer.execute=addItem at index \(index), \(item)")
        guard !isAlreadyQueued(item) else {
            return
        }

        let insertIndex = min(max(0, index), avQueuePlayer.queuedAudioTracks.count)
        if insertIndex >= avQueuePlayer.queuedAudioTracks.count {
            addItem(item)
            return
        }

        if insertIndex == 0 {
            registerTrackObservers(item)
            avQueuePlayer.queuedAudioTracks.insert(item, at: 0)
            try rebuildQueuePreservingCurrentPlayback()
            onStatus(.rmxstatus_ITEM_ADDED, trackId: item.trackId, param: item.toDict())
            return
        }

        addTrackObservers(item)
        let afterItem = avQueuePlayer.queuedAudioTracks[insertIndex - 1]
        avQueuePlayer.insert(item, after: afterItem)
    }

    func moveItem(from: Int, to: Int) throws {
        let count = avQueuePlayer.queuedAudioTracks.count
        guard from >= 0, from < count, to >= 0, to < count else {
            throw RmxAudioPlayerError.indexOutOfBounds
        }
        if from == to {
            return
        }

        let item = avQueuePlayer.queuedAudioTracks.remove(at: from)
        avQueuePlayer.queuedAudioTracks.insert(item, at: to)
        try rebuildQueuePreservingCurrentPlayback()

        onStatus(.rmxstatus_ITEM_MOVED, trackId: item.trackId, param: [
            "from": NSNumber(value: from),
            "to": NSNumber(value: to),
            "currentIndex": NSNumber(value: avQueuePlayer.currentIndex() ?? 0),
        ])
    }

    func replaceItem(at index: Int?, id: String?, with replacementInfo: [String: Any]) throws {
        let resolvedIndex: Int
        if let index = index {
            resolvedIndex = index
        } else if let id = id {
            resolvedIndex = (findTrack(byId: id)?["index"] as? NSNumber)?.intValue ?? -1
        } else {
            throw RmxAudioPlayerError.indexNotFound
        }

        guard resolvedIndex >= 0, resolvedIndex < avQueuePlayer.queuedAudioTracks.count else {
            throw RmxAudioPlayerError.indexOutOfBounds
        }

        var trackInfo = replacementInfo
        let existing = avQueuePlayer.queuedAudioTracks[resolvedIndex]
        if trackInfo["trackId"] == nil || (trackInfo["trackId"] as? String)?.isEmpty == true {
            trackInfo["trackId"] = existing.trackId ?? ""
        }

        // The queued placeholder exists to drop a DRM session. AVQueuePlayer preloads the
        // next item, so inserting https://localhost/queued makes Next fail with -1004 and a
        // later rebuild (currentIndex nil after the object swap) restarts at track 0.
        if Self.isQueuedPlaceholder(trackInfo) {
            if avQueuePlayer.currentAudioTrack !== existing {
                existing.drmSession?.release()
                existing.drmSession = nil
            }
            onStatus(.rmxstatus_ITEM_REPLACED, trackId: existing.trackId, param: existing.toDict())
            return
        }

        guard let replacement = AudioTrack.initWithDictionary(trackInfo, onDrmError: { [weak self] trackId, error in
            self?.reportDrmError(trackId: trackId, error: error)
        }) else {
            throw RmxAudioPlayerError.trackIdNotFound
        }

        let isCurrent = avQueuePlayer.currentAudioTrack === existing
        unregisterTrackObservers(existing)
        registerTrackObservers(replacement)
        avQueuePlayer.queuedAudioTracks[resolvedIndex] = replacement
        if isCurrent {
            startDrmSession(of: replacement)
            // Stream→local swap of the playing item: do not keep the old stream head
            // (often the end) or auto-play before FairPlay is ready. JS follows with
            // playTrackById. A paused FairPlay .movpkg with
            // canUseNetworkResourcesForLiveStreamingWhilePaused=false never becomes ready,
            // so this path does not pause. Replacing any other item must not rebuild the
            // queue — removeAllItems flips currentItem between the two tracks.
            if replacement.downloadId != nil {
                let wasPlaying = avQueuePlayer.isPlaying
                isWaitingToStartPlayback = wasPlaying
                try rebuildQueuePreservingCurrentPlayback(
                    seekTo: Float(replacement.startPositionSeconds),
                    resumePlaying: false,
                    currentIndex: resolvedIndex
                )
            } else {
                try rebuildQueuePreservingCurrentPlayback(currentIndex: resolvedIndex)
            }
        } else if !avQueuePlayer.replaceFutureItem(existing, with: replacement) {
            try rebuildQueuePreservingCurrentPlayback(currentIndex: resolvedIndex)
        }
        onStatus(.rmxstatus_ITEM_REPLACED, trackId: replacement.trackId, param: replacement.toDict())
    }

    /// Reinserts the (already-mutated) `queuedAudioTracks` into the native AVQueuePlayer queue and
    /// restores playback position/state, for use by moveItem/replaceItem/addItem(at: 0).
    ///
    /// Deliberately does NOT go through setTracks(): setTracks() unconditionally tears down and
    /// re-registers KVO/NotificationCenter observers for every track via addTrackObservers(),
    /// which (a) re-fires RMXSTATUS_ITEM_ADDED for tracks that aren't new, contradicting the
    /// "no playback interruption" contract of these APIs, and (b) would double-register KVO
    /// observers on tracks that were never removed from the queue (removeAllTrackObservers() only
    /// clears NotificationCenter observers, not KVO). Callers are responsible for registering/
    /// removing observers for whichever single track actually changed identity.
    private static func isQueuedPlaceholder(_ trackInfo: [String: Any]) -> Bool {
        guard let raw = trackInfo["assetUrl"] as? String, let url = URL(string: raw) else {
            return false
        }
        return url.host?.lowercased() == "localhost" && url.path == "/queued"
    }

    private func rebuildQueuePreservingCurrentPlayback(
        seekTo: Float? = nil,
        resumePlaying: Bool = true,
        currentIndex preservedIndex: Int? = nil
    ) throws {
        let tracks = avQueuePlayer.queuedAudioTracks
        guard !tracks.isEmpty else {
            return
        }

        // After the current AudioTrack object is swapped out of queuedAudioTracks,
        // currentIndex() cannot find it and would restart the queue at item 0.
        let currentIdx = preservedIndex ?? avQueuePlayer.currentIndex() ?? 0
        let seekPos = seekTo ?? getTrackCurrentTime(nil)
        let wasPlaying = avQueuePlayer.isPlaying
        let rate = avQueuePlayer.rate
        let targetTime: CMTime
        if let seekTo {
            targetTime = CMTimeMakeWithSeconds(Float64(seekTo), preferredTimescale: 1000)
        } else if seekPos > 0 {
            targetTime = CMTimeMakeWithSeconds(Float64(seekPos), preferredTimescale: 1000)
        } else {
            targetTime = .zero
        }

        isReplacingItems = true
        defer { isReplacingItems = false }

        let ok: Bool
        if currentIdx == 0 {
            ok = avQueuePlayer.replaceAllItems(with: tracks)
        } else {
            ok = avQueuePlayer.rebuildLiveQueue(fromLogicalIndex: currentIdx, targetTime: targetTime)
        }
        guard ok else {
            throw RmxAudioPlayerError.queueMutationFailed("rebuildQueuePreservingCurrentPlayback")
        }

        if currentIdx == 0 && seekPos > 0 && seekTo == nil {
            seek(to: seekPos, isCommand: false)
        }

        if resumePlaying && wasPlaying {
            if rate > 0 {
                avQueuePlayer.rate = rate
            }
            playCommand(false)
        } else if resumePlaying {
            pauseCommand(false)
        }
    }
    func addAllItems(_ items: [AudioTrack]) {
        addTracks(items, startPosition: -1)
    }

    func removeItems(_ items: JSArray) -> Int {
        print("RmxAudioPlayer.execute=removeItems, \(items)")

        var removed = 0
        if items.count > 0 {
            for item in items {
                guard let item = item as? [String: Any] else {
                    continue
                }

                if let id = item["id"] as? String {
                    do {
                        try removeItem(id)
                        removed += 1
                    } catch {}
                }
                else if let index = (item["index"] as? NSNumber)?.intValue {
                    do {
                        try removeItem(index)
                        removed += 1
                    } catch {}
                }

            }
        }

        return removed
    }

    func clearAllItems() {
        print("RmxAudioPlayer.execute=clearAllItems")
        removeAllTracks()
    }

    func playTrack(index: Int, positionTime: Float?) throws {
        guard (0..<avQueuePlayer.queuedAudioTracks.count).contains(index) else {
            throw RmxAudioPlayerError.indexOutOfBounds
        }
        beginQueuedTrack(at: index, positionTime: positionTime)
    }

    func playTrack(_ trackId: String, positionTime: Float?) throws {
        guard !avQueuePlayer.queuedAudioTracks.isEmpty else {
            throw RmxAudioPlayerError.playlistEmpty
        }
        let result = findTrack(byId: trackId)
        let idx = result?["index"] as? Int ?? -1
        guard idx >= 0 else {
            throw RmxAudioPlayerError.trackIdNotFound
        }
        beginQueuedTrack(at: idx, positionTime: positionTime)
    }

    /// An explicit position is written onto the track and resumed there, including when that
    /// id is already current. `setCurrentIndex` otherwise seeks the new item to 0, and that
    /// seek lands after the requested time. An omitted position does not move the head.
    private func beginQueuedTrack(at index: Int, positionTime: Float?) {
        let sameTrack = avQueuePlayer.currentIndex() == index
        let wasPlaying = avQueuePlayer.isPlaying
        if let positionTime {
            avQueuePlayer.queuedAudioTracks[index].startPositionSeconds = Double(positionTime)
        }
        if !sameTrack {
            if positionTime != nil {
                avQueuePlayer.setCurrentIndex(index, completionHandler: { _ in }, resumeAtSavedPosition: true)
            } else {
                avQueuePlayer.setCurrentIndex(index)
            }
        } else if let positionTime {
            seek(to: positionTime, isCommand: false)
        }
        if !(sameTrack && wasPlaying) {
            playCommand(false)
        }
        if avQueuePlayer.currentAudioTrack?.status != .readyToPlay {
            isWaitingToStartPlayback = true
        }
    }

    func setPlaybackRate(_ rate: Float) {
        avQueuePlayer.rate = rate
    }

    // Not supporten in IOS ?https://developer.apple.com/documentation/avfoundation/avplayer/1390127-volume
    func setPlaybackVolume(_ volume: Float) {
        avQueuePlayer.volume = volume
    }

    func setLoopAll(_ loop: Bool) {
        self.loop = loop

        print("RmxAudioPlayer.execute=setLoopAll, \(loop)")
    }


    // MARK: - Capacitor interface

    ///
    /// Capacitor interface
    ///
    /// These are basically just passing through to the core functionality of the queue and this player.
    ///
    /// These functions don't really do anything interesting by themselves.
    func selectTrack(index: Int, positionTime: Float? = nil) throws {
        guard index >= 0 && index < avQueuePlayer.queuedAudioTracks.count else {
            throw RmxAudioPlayerError.indexOutOfPlaylistBounds
        }
        avQueuePlayer.setCurrentIndex(index)
        if let positionTime = positionTime {
            seek(to: positionTime, isCommand: false)
        }
    }

    func selectTrack(id: String, positionTime: Float? = nil) throws {
        guard !avQueuePlayer.queuedAudioTracks.isEmpty else {
            throw RmxAudioPlayerError.queueEmpty
        }
        let result = findTrack(byId: id)
        let idx = (result?["index"] as? NSNumber)?.intValue ?? 0

        if idx >= 0 {
            avQueuePlayer.setCurrentIndex(idx)
            if let positionTime = positionTime {
                seek(to: positionTime, isCommand: false)
            }
        }
    }

    func removeItem(_ index: Int) throws {
        guard index > -1 && index < avQueuePlayer.queuedAudioTracks.count else {
            throw RmxAudioPlayerError.indexNotFound
        }
        let item = avQueuePlayer.queuedAudioTracks[index]
        removeTrackObservers(item)
        avQueuePlayer.remove(item)
        onStatus(.rmxstatus_ITEM_REMOVED, trackId: item.trackId, param: item.toDict())
    }

    func removeItem(_ id: String) throws {
        let result = findTrack(byId: id)
        let idx = (result?["index"] as? NSNumber)?.intValue ?? 0
        let track = result?["track"] as? AudioTrack

        guard idx >= 0 else {
            throw RmxAudioPlayerError.trackNotFoundById(id)
        }
        // AudioTrack* item = [self avQueuePlayer].itemsForPlayer[idx];
        removeTrackObservers(track)

        if let track = track {
            avQueuePlayer.remove(track)
        }
        onStatus(.rmxstatus_ITEM_REMOVED, trackId: track?.trackId, param: track?.toDict())
    }

    private func startDrmSession(of track: AudioTrack?) {
        track?.startDrmSessionIfNeeded()
        reportPlayState(to: track)
    }

    private func reportPlayState(to track: AudioTrack?) {
        track?.drmSession?.setPlaying(avQueuePlayer.timeControlStatus != .paused)
    }

    // MARK: - player actions

    ///
    /// Player actions.
    ///
    /// These are the public API for the player and wrap most of the complexity of the queue.
    func playCommand(_ isCommand: Bool) {
        wasPlayingInterrupted = false
        initializeMPCommandCenter()
        // Re-arm the periodic observer if it was removed by a prior releaseResources() call.
        installPlaybackTimeObserverIfNeeded()
        
        // Always re-activate after native video handoff — `isOtherAudioPlaying` can still be true
        // briefly while AVPlayerViewController tears down, which previously skipped setActive.
        activateAudioSession()

        if resetStreamOnPause,
           let currentTrack = avQueuePlayer.currentAudioTrack,
           currentTrack.isStream {
            print( "music-stream-play")
            avQueuePlayer.seek(to: .positiveInfinity, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTrack.seek(to: .positiveInfinity, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }

            print( "music-controls-play ")

        if refuseIfOfflineExpired(avQueuePlayer.currentAudioTrack) {
            return
        }
        avQueuePlayer.actionAtItemEnd = .advance
        avQueuePlayer.play()
    }

    func pauseCommand(_ isCommand: Bool) {
        wasPlayingInterrupted = false
        initializeMPCommandCenter()
        avQueuePlayer.pause()

        // When the track is a stream, we do not want it to hold the buffer at the current location;
        // it does in fact continue buffering afterwards but the buffer on iOS is rather small, so you'll end up
        // reaching a point where you jump forward in time however long you were paused.
        // The correct behavior for streams is to pick up at the current LIVE point in the stream, which we accomplish
        // by seeking to the "end" of the stream.
        if resetStreamOnPause,
           let currentTrack = avQueuePlayer.currentAudioTrack,
           currentTrack.isStream {
            avQueuePlayer.seek(to: .positiveInfinity, toleranceBefore: .zero, toleranceAfter: .zero)
            currentTrack.seek(to: .positiveInfinity, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        }

        if isCommand {
            let action = "music-controls-pause"
            print("\(action)")
        }
    }

    func playPrevious(_ isCommand: Bool) {
        wasPlayingInterrupted = false
        initializeMPCommandCenter()

        avQueuePlayer.playPreviousItem()

        if isCommand {
            let action = "music-controls-previous"
            print("\(action)")

            let playerItem = avQueuePlayer.currentAudioTrack
            var param: [String : Any]? = nil
            if let to = playerItem?.toDict() {
                param = [
                    "currentIndex": NSNumber(value: avQueuePlayer.currentIndex() ?? 0),
                    "currentItem": to
                ]
            }
            onStatus(.rmx_STATUS_SKIP_BACK, trackId: playerItem?.trackId, param: param)
        }
    }

    func playNext(_ isCommand: Bool) {
        wasPlayingInterrupted = false
        initializeMPCommandCenter()

        avQueuePlayer.advanceToNextItem()

        if isCommand {
            let action = "music-controls-next"
            print("\(action)")

            let playerItem = avQueuePlayer.currentAudioTrack
            var param: [String : Any]? = nil
            if let to = playerItem?.toDict() {
                param = [
                    "currentIndex": NSNumber(value: avQueuePlayer.currentIndex() ?? 0),
                    "currentItem": to
                ]
            }
            onStatus(.rmx_STATUS_SKIP_FORWARD, trackId: playerItem?.trackId, param: param)
        }
    }

    func seek(to positionTime: Float, isCommand: Bool) {
        //Handle seeking with the progress slider on lockscreen or control center
        wasPlayingInterrupted = false
        initializeMPCommandCenter()

        let playerItem = avQueuePlayer.currentAudioTrack
        // Never seek a FairPlay/.movpkg item before readyToPlay — including 0.
        // A seek here cancels the pending play() and the item never starts.
        if playerItem?.status != .readyToPlay {
            if positionTime > 0 {
                playerItem?.startPositionSeconds = Double(positionTime)
            }
            print("RmxAudioPlayer.seek deferred until ready: \(positionTime)")
            return
        }

        let seekToTime = CMTimeMakeWithSeconds(Float64(positionTime), preferredTimescale: 1000)
        avQueuePlayer.seek(to: seekToTime, toleranceBefore: .zero, toleranceAfter: .zero)

        let action = "music-controls-seek-to"
        print(String(format: "%@ %.3f", action, positionTime))

        // Internal restores (replaceItem/setTracks/playTrackById) must not persist viewedUntil.
        if isCommand {
            onStatus(.rmxstatus_SEEK, trackId: playerItem?.trackId, param: [
                "position": NSNumber(value: positionTime)
            ])
        }
    }

    func setVolume(_ volume: Float) {
        avQueuePlayer.volume = volume
    }

    func addTracks(_ tracks: [AudioTrack], startPosition: Float) {
        let newTracks = tracks.filter { !isAlreadyQueued($0) }
        guard !newTracks.isEmpty else {
            return
        }
        for playerItem in newTracks {
            addTrackObservers(playerItem)
        }

        avQueuePlayer.appendItems(newTracks)

        if startPosition > 0 {
            seek(to: startPosition, isCommand: false)
        }
    }

    func setTracks(_ tracks: [AudioTrack], startIndex: Int, startPosition: Float) {
        avQueuePlayer.removeAllTrackObservers()
        
        isReplacingItems = true
        print("RmxAudioPlayer[setTracks] replacing tracks ")
        let replaced = avQueuePlayer.replaceAllItems(with: tracks)
        
        print("RmxAudioPlayer[setTracks] replacing finished ")
        guard replaced else {
            isReplacingItems = false
            print("RmxAudioPlayer[setTracks] replaceAllItems failed — skipping index/seek")
            return
        }
        for playerItem in tracks {
            addTrackObservers(playerItem)
        }
        
        isReplacingItems = false
        print("RmxAudioPlayer[setTracks] added track observers ")
        if !avQueuePlayer.queuedAudioTracks.isEmpty {
            if startIndex >= 0 {
                avQueuePlayer.setCurrentIndex(startIndex)
            }
            startDrmSession(of: avQueuePlayer.currentAudioTrack)
        }
        
        if startPosition > 0 {
            seek(to: startPosition, isCommand: false)
        }
    }

    func removeAllTracks() {
        for item in avQueuePlayer.queuedAudioTracks {
            removeTrackObservers(item)
            onStatus(.rmxstatus_ITEM_REMOVED, trackId: item.trackId, param: item.toDict())
        }

        avQueuePlayer.removeAllItems()
        wasPlayingInterrupted = false

        // Clear lock screen player info when playlist is cleared
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    // MARK: - remote control events

    ///
    /// Events - receive events from the iOS remote controls and command center.
    @objc func play(_ event: MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus {
        playCommand(true)
        return .success
    }

    @objc func pause(_ event: MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus {
        pauseCommand(true)
        return .success
    }

    @objc func togglePlayPauseTrackEvent(_ event: MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus {
        if avQueuePlayer.isPlaying {
            pauseCommand(true)
        } else {
            playCommand(true)
        }
        return .success
    }

    @objc func prevTrackEvent(_ event: MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus {
        playPrevious(true)
        return .success
    }

    @objc func nextTrackEvent(_ event: MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus {
        playNext(true)
        return .success
    }

    @objc func changedThumbSlider(onLockScreen event: MPChangePlaybackPositionCommandEvent?) -> MPRemoteCommandHandlerStatus {
        seek(to: Float(event?.positionTime ?? 0.0), isCommand: true)
        return .success
    }

    // MARK: - notifications

    ///
    /// Notifications
    ///
    /// These handle the events raised by the queue and the player items.
    @objc func itemStalledPlaying(_ notification: Notification?) {
        // This happens when the network is insufficient to continue playback. Guarded like the
        // executePeriodicUpdate backstop below so only one RMXSTATUS_STALLED fires per episode.
        guard !isStalled else { return }
        isStalled = true

        let playerItem = avQueuePlayer.currentAudioTrack
        let trackStatus = getStatusItem(playerItem)

        onStatus(.rmxstatus_STALLED, trackId: playerItem?.trackId, param: trackStatus)
    }

    @objc func playerItemDidReachEnd(_ notification: Notification?) {
        if let object = notification?.object {
            print("Player item reached end: \(object)")
        }
        let playerItem = notification?.object as? AudioTrack
        // When an item finishes, immediately scrub it back to the beginning
        // so that the visual indicators show you can "play again" or whatever.
        // Might make sense to have a flag for this behavior.
        playerItem?.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)

        let trackStatus = getStatusItem(playerItem)
        onStatus(.rmxstatus_COMPLETED, trackId: playerItem?.trackId, param: trackStatus)
        if (avQueuePlayer.isAtEnd) {
            onStatus(.rmxstatus_PLAYLIST_COMPLETED, trackId: "INVALID", param: nil)
        }
        
        if loop && avQueuePlayer.isAtEnd {
            print("Last music in playlist play ended, loop back.")
            // Native loop restart, not an explicit JS track selection — resume track 0 at its
            // saved position, matching advanceToNextItem's wraparound.
            avQueuePlayer.setCurrentIndex(0, completionHandler: { _ in }, resumeAtSavedPosition: true)
            if !refuseIfOfflineExpired(avQueuePlayer.currentAudioTrack) {
                avQueuePlayer.play()
            }
        }
    }

    @objc func handleAudioSessionInterruption(_ interruptionNotification: Notification?) {
        if let interruptionNotification = interruptionNotification {
            print("Audio session interruption received: \(interruptionNotification)")
        }
        guard let userInfo = interruptionNotification?.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let interruptionType = AVAudioSession.InterruptionType(rawValue: typeValue) else {
                print("notification.userInfo?[AVAudioSessionInterruptionTypeKey]",
                      interruptionNotification?.userInfo?[AVAudioSessionInterruptionTypeKey] as Any)
              return
        }

        switch interruptionType {
        case AVAudioSession.InterruptionType.began:
                print("AVAudioSessionInterruptionTypeBegan")
                if avQueuePlayer.isPlaying {
                    wasPlayingInterrupted = true
                }

                // [[self avQueuePlayer] pause];
                pauseCommand(false)
        case AVAudioSession.InterruptionType.ended:
                print("AVAudioSessionInterruptionTypeEnded")
            guard let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt else { return }
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            if options.contains(.shouldResume) {
                if wasPlayingInterrupted {
                    if !refuseIfOfflineExpired(avQueuePlayer.currentAudioTrack) {
                        avQueuePlayer.play()
                    }
                }
            } else {
                // Interruption ended. Playback should not resume.
            }
            wasPlayingInterrupted = false
            default:
                break
        }
    }

    /*
     * This method only executes while the queue is playing, so we can use the playback position event.
     */
    func executePeriodicUpdate(_ time: CMTime) {
        guard let playerItem = avQueuePlayer.currentAudioTrack else { return }

        if !CMTIME_IS_INDEFINITE(playerItem.currentTime()) {
            updateNowPlayingTrackInfo(playerItem, updateTrackData: false)
            checkForStall(playerItem)
            if avQueuePlayer.isPlaying && !isStalled {
                let trackStatus = getStatusItem(playerItem)
                onStatus(.rmxstatus_PLAYBACK_POSITION, trackId: playerItem.trackId, param: trackStatus)
            }
        }

        return
    }

    /// Issue #143 parity backstop: `AVPlayerItemPlaybackStalledNotification` is the primary
    /// signal, but polling `currentTime` directly (as Android/Web do) also catches playback that
    /// is genuinely frozen without that notification ever firing.
    private func checkForStall(_ playerItem: AudioTrack) {
        guard avQueuePlayer.isPlaying else {
            lastProgressPositionMs = nil
            lastProgressObservedAtMs = nil
            return
        }

        let positionMs = Double(getTrackCurrentTime(playerItem)) * 1000.0
        let nowMs = Date().timeIntervalSince1970 * 1000.0

        // The first observation after (re)arming only establishes a baseline — it is not
        // evidence of a genuine resume, so it must not clear a stall itemStalledPlaying already
        // reported.
        guard let lastPositionMs = lastProgressPositionMs else {
            lastProgressPositionMs = positionMs
            lastProgressObservedAtMs = nowMs
            return
        }

        if positionMs != lastPositionMs {
            lastProgressPositionMs = positionMs
            lastProgressObservedAtMs = nowMs
            isStalled = false
            return
        }

        if !isStalled, let lastObservedAtMs = lastProgressObservedAtMs,
                RmxAudioPlayer.hasStalled(msSinceLastProgress: nowMs - lastObservedAtMs, thresholdMs: stallTimeoutMs) {
            isStalled = true
            let trackStatus = getStatusItem(playerItem)
            onStatus(.rmxstatus_STALLED, trackId: playerItem.trackId, param: trackStatus)
        }
    }

    /// Pure decision mirroring Android's `PlaylistPlaybackPolicy.hasStalled` — split out so it is
    /// directly testable: a live `AVPlayer` never reports genuine progress against an
    /// unloaded/undownloadable asset in this test target (see PositionResumeTests), so
    /// `checkForStall`'s actual state tracking can't be exercised end-to-end here.
    static func hasStalled(msSinceLastProgress: Double, thresholdMs: Double) -> Bool {
        msSinceLastProgress >= thresholdMs
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey : Any]?, context: UnsafeMutableRawPointer?) {
        guard let change = change else {
            return
        }

        switch keyPath {
        case "currentItem":
            // only fire on real change!
            let player = object as? AVBidirectionalQueuePlayer
            let playerItem = player?.currentAudioTrack
            if playerItem != nil {
                guard !isReplacingItems && self.lastTrackId != playerItem?.trackId else {
                    return
                }
                print("observe change currentItem: lastTrackId \(self.lastTrackId ?? "nil") playerItem: \(playerItem?.trackId ?? "nil")")
                self.lastTrackId = playerItem?.trackId
                handleCurrentItemChanged(playerItem)
            }  else {
                self.lastTrackId = nil
            }
            
        case "rate":
            guard lastRate != change[.newKey] as? Float else {
                return // todo should call super instead or?
            }
            self.lastRate = change[.newKey] as? Float
            let player = object as? AVBidirectionalQueuePlayer

            guard let playerItem = player?.currentAudioTrack else { return }

            let trackStatus = getStatusItem(playerItem)
            print("Playback rate changed: \(String(describing: change[.newKey])), is playing: \(player?.isPlaying ?? false)")

            // Use the new rate value to determine playing/paused state.
            // player?.isPlaying (= timeControlStatus == .playing) is false during the
            // .waitingToPlayAtSpecifiedRate transition right after play() is called, which
            // would emit a spurious PAUSE event and leave JS stuck in PAUSED state until the
            // periodic PLAYBACK_POSITION event corrects it ~1 second later.
            let newRate = change[.newKey] as? Float ?? 0
            if newRate != 0 {
                onStatus(.rmxstatus_PLAYING, trackId: playerItem.trackId, param: trackStatus)
            } else {
                onStatus(.rmxstatus_PAUSE, trackId: playerItem.trackId, param: trackStatus)
            }
        case "status":
            // Never drop one: readyToPlay runs the deferred seek, failed reports the error.
            DispatchQueue.main.async { [self] in
                handleTrackStatusEvent(object as? AudioTrack)
            }
        case "timeControlStatus":
            let player = object as? AVBidirectionalQueuePlayer

            guard let playerItem = player?.currentAudioTrack else {
                return
            }
            reportPlayState(to: playerItem)
            guard lastTrackId != playerItem.trackId || player?.isAtBeginning ?? false else {
                return // todo should call super instead or?
            }

            let trackStatus = getStatusItem(playerItem)
            print("TCSPlayback rate changed: \(String(describing: change[.newKey])), is playing: \(player?.isPlaying ?? false)")

            if player?.timeControlStatus == .playing {
                onStatus(.rmxstatus_PLAYING, trackId: playerItem.trackId, param: trackStatus)
            } else if player?.timeControlStatus == .waitingToPlayAtSpecifiedRate {
                onStatus(.rmxstatus_BUFFERING, trackId: playerItem.trackId, param: trackStatus)
            } else {
                onStatus(.rmxstatus_PAUSE, trackId: playerItem.trackId, param: trackStatus)
            }
        case "duration":
            DispatchQueue.main.async { [self] in
                handleTrackDuration(object as? AudioTrack)
            }
        case "loadedTimeRanges":
            let playerItem = object as? AudioTrack
            handleTrackBuffering(playerItem)
        default:
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
        }
    }

    func updateNowPlayingTrackInfo(_ playerItem: AudioTrack?, updateTrackData: Bool) {
        let currentItem = playerItem ?? avQueuePlayer.currentAudioTrack
        let nowPlayingInfoCenter = MPNowPlayingInfoCenter.default()
        self.nowPlayingInfoQueue.sync {
            if updatedNowPlayingInfo == nil {
                let nowPlayingInfo = nowPlayingInfoCenter.nowPlayingInfo
                updatedNowPlayingInfo = nowPlayingInfo ?? [:]
            }
        }

        var currentTime: Float? = nil
        if let currentTime1 = currentItem?.currentTime() {
            currentTime = Float(CMTimeGetSeconds(currentTime1))
        }
        var duration: Float? = nil
        if let duration1 = currentItem?.duration {
            duration = Float(CMTimeGetSeconds(duration1))
        }
        if CMTIME_IS_INDEFINITE(currentItem!.duration) {
            duration = 0
        }

        self.nowPlayingInfoQueue.sync {
            if updateTrackData {
                updatedNowPlayingInfo![MPMediaItemPropertyArtist] = currentItem?.artist
                updatedNowPlayingInfo![MPMediaItemPropertyTitle] = currentItem?.title
                updatedNowPlayingInfo![MPMediaItemPropertyAlbumTitle] = currentItem?.album

                updateNowPlayingArtwork(currentItem?.albumArt?.absoluteString)
            }
            updatedNowPlayingInfo![MPMediaItemPropertyPlaybackDuration] = duration ?? 0.0
            updatedNowPlayingInfo![MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime ?? 0.0
            updatedNowPlayingInfo![MPNowPlayingInfoPropertyPlaybackRate] = 1.0

            MPNowPlayingInfoCenter.default().nowPlayingInfo = updatedNowPlayingInfo
        }

        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.nextTrackCommand.isEnabled = !avQueuePlayer.isAtEnd
        commandCenter.previousTrackCommand.isEnabled = !avQueuePlayer.isAtBeginning
    }

    private func updateNowPlayingArtwork(_ coverUriOrNil: String?) {
        guard let coverUri = coverUriOrNil else {
            updatedNowPlayingInfo?.removeValue(forKey: MPMediaItemPropertyArtwork)
            return
        }

        if coverUri.hasPrefix("http://") || coverUri.hasPrefix("https://") {
            guard let coverImageUrl = URL(string: coverUri) else {
                updatedNowPlayingInfo?.removeValue(forKey: MPMediaItemPropertyArtwork)
                return
            }

            if let cachedArtwork = coverArtworkCache.object(forKey: coverImageUrl as NSURL) {
                updatedNowPlayingInfo?[MPMediaItemPropertyArtwork] = cachedArtwork
                return
            }

            updatedNowPlayingInfo?.removeValue(forKey: MPMediaItemPropertyArtwork)

            URLSession.shared.dataTask(with: coverImageUrl) { [weak self] data, response, error in
                guard
                    error == nil,
                    let httpResponse = response as? HTTPURLResponse,
                    (200..<300).contains(httpResponse.statusCode),
                    let self = self,
                    let data = data,
                    let coverImage = UIImage(data: data),
                    self.isCoverImageValid(coverImage)
                else {
                    return
                }

                DispatchQueue.main.async {
                    let artwork = MPMediaItemArtwork(boundsSize: coverImage.size) { _ in coverImage }
                    self.coverArtworkCache.setObject(artwork, forKey: coverImageUrl as NSURL)

                    guard self.avQueuePlayer.currentAudioTrack?.albumArt?.absoluteString == coverUri else {
                        return
                    }

                    self.nowPlayingInfoQueue.sync {
                        self.updatedNowPlayingInfo?[MPMediaItemPropertyArtwork] = artwork
                        MPNowPlayingInfoCenter.default().nowPlayingInfo = self.updatedNowPlayingInfo
                    }
                }
            }.resume()
            return
        }

        if let mediaItemArtwork = createCoverArtwork(coverUri) {
            updatedNowPlayingInfo?[MPMediaItemPropertyArtwork] = mediaItemArtwork
        } else {
            updatedNowPlayingInfo?.removeValue(forKey: MPMediaItemPropertyArtwork)
        }
    }

    private func createCoverArtwork(_ coverUri: String) -> MPMediaItemArtwork? {
        guard
            FileManager.default.fileExists(atPath: coverUri),
            let coverImage = UIImage(contentsOfFile: coverUri),
            isCoverImageValid(coverImage)
        else {
            return nil
        }

        return MPMediaItemArtwork(boundsSize: coverImage.size) { _ in coverImage }
    }

    private func isCoverImageValid(_ coverImage: UIImage) -> Bool {
        return coverImage.ciImage != nil || coverImage.cgImage != nil
    }

    func handleCurrentItemChanged(_ playerItem: AudioTrack?) {
        isStalled = false
        lastProgressPositionMs = nil
        lastProgressObservedAtMs = nil

        if let playerItem = playerItem {
            print("Queue changed current item to: \(playerItem.trackId ?? "nil")")
            // NSLog(@"New music name: %@", ((AVURLAsset*)playerItem.asset).URL.pathComponents.lastObject);
            print("New item ID: \(playerItem.trackId ?? "")")
            print("Queue is at end: \(avQueuePlayer.isAtEnd ? "YES" : "NO")")
            // When an item starts, immediately scrub it back to the beginning
            //playerItem.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
            // Update the command center
            updateNowPlayingTrackInfo(playerItem, updateTrackData: true)
        } else if loop {
            return
        }

        var info: [String: Any] = [:]
        if let to = playerItem != nil ? playerItem?.toDict() : [:] {
            info = [
                "currentItem": to,
                "currentIndex": NSNumber(value: avQueuePlayer.currentIndex() ?? 0),
                "isAtEnd": NSNumber(value: avQueuePlayer.isAtEnd),
                "isAtBeginning": NSNumber(value: avQueuePlayer.isAtBeginning),
                "hasNext": NSNumber(value: !avQueuePlayer.isAtEnd),
                "hasPrevious": NSNumber(value: !avQueuePlayer.isAtBeginning)
            ]
        }
        let trackId = playerItem != nil ? playerItem?.trackId : "NONE"
        
        print("Update Track changed: \(info)")
        onStatus(.rmxstatus_TRACK_CHANGED, trackId: trackId, param: info)

        if let playerItem, refuseIfOfflineExpired(playerItem) {
            return
        }

        if let playerItem {
            startDrmSession(of: playerItem)
        }

        if avQueuePlayer.isAtEnd && avQueuePlayer.currentItem == nil {
            if !loop {
                avQueuePlayer.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }

            if !avQueuePlayer.queuedAudioTracks.isEmpty && !isReplacingItems {
                onStatus(.rmxstatus_PLAYLIST_COMPLETED, trackId: "INVALID", param: nil)
            }

            if loop && !avQueuePlayer.queuedAudioTracks.isEmpty {
                // Native loop restart, not an explicit JS track selection — resume track 0 at its
                // saved position, matching advanceToNextItem's wraparound.
                avQueuePlayer.setCurrentIndex(0, completionHandler: { _ in }, resumeAtSavedPosition: true)
                // not playing here
            } else {
                onStatus(.rmxstatus_STOPPED, trackId: "INVALID", param: nil)
            }
        }
    }

    func handleTrackStatusEvent(_ playerItem: AudioTrack?) {
        guard let playerItem = playerItem else {
            return
        }
        // NSString* name = ((AVURLAsset*)playerItem.asset).URL.pathComponents.lastObject;
        let name = playerItem.trackId
        let status = playerItem.status

        // Switch over the status
        switch status {
            case .readyToPlay:
                print("PlayerItem status changed to AVPlayerItemStatusReadyToPlay [\(name ?? "")]")
                let trackStatus = getStatusItem(playerItem)
                onStatus(.rmxstatus_CANPLAY, trackId: playerItem.trackId, param: trackStatus)

                if playerItem.startPositionSeconds > 0 {
                    let pending = Float(playerItem.startPositionSeconds)
                    playerItem.startPositionSeconds = 0
                    // Treat deferred scrub/resume as a user seek so JS gets RMXSTATUS_SEEK
                    // and keeps currentPosition / viewedUntil aligned with the native head.
                    seek(to: pending, isCommand: true)
                }

                if isWaitingToStartPlayback {
                    isWaitingToStartPlayback = false
                    print("RmxAudioPlayer[setPlaylistItems] is beginning playback after waiting for ReadyToPlay event")
                    playCommand(false)
                }
            case .failed:
                // Failed. Examine AVPlayerItem.error. Freeze the queue so a DRM miss
                // does not advance to the next lecture.
                isWaitingToStartPlayback = false
                avQueuePlayer.actionAtItemEnd = .none
                avQueuePlayer.pause()
                var errorMsg = ""
                var errorCode = RmxAudioErrorType.rmxerr_NONE_SUPPORTED
                if let error = playerItem.error {
                    print("\(error)")
                    errorMsg = "Error playing audio track: \((error as NSError).localizedFailureReason ?? "")"
                    errorCode = RmxAudioPlayer.errorType(for: error as NSError)
                }
                print("AVPlayerItemStatusFailed: \(errorMsg)")
                let errorParam = createError(withCode: errorCode, message: errorMsg)
                onStatus(.rmxstatus_ERROR, trackId: playerItem.trackId, param: errorParam)
            case .unknown:
                print("PlayerItem status changed to AVPlayerItemStatusUnknown [\(name ?? "")]")
                // Not ready
            default:
                break
        }
    }

    func handleTrackDuration(_ playerItem: AudioTrack?) {
        // This function isn't all that useful really in terms of state management.
        // It doesn't always fire, and it is not needed because the queue's periodic update can also
        // deliver this info.
        //NSString* name = ((AVURLAsset*)playerItem.asset).URL.pathComponents.lastObject;

        guard let playerItem = playerItem else { return }

        if !CMTIME_IS_INDEFINITE(playerItem.duration) {
            let duration = CMTimeGetSeconds(playerItem.duration)
            print("The track duration was changed [\(playerItem.trackId ?? "")]: \(duration)")

            // We will still report the duration though.
            let trackStatus = getStatusItem(playerItem)
            onStatus(.rmxstatus_DURATION, trackId: playerItem.trackId, param: trackStatus)
        } else if let url = (playerItem.asset as? AVURLAsset)?.url {
            print("Item duration is indefinite (unknown): \(url)")
        }
    }

    func handleTrackBuffering(_ playerItem: AudioTrack?) {
        //NSString* name = ((AVURLAsset*)playerItem.asset).URL.pathComponents.lastObject;
        let name = playerItem?.trackId
        let trackStatus = getStatusItem(playerItem)

        print(
            String(format: " . . . %.5f -> %.5f (%.1f %%) [%@]",
                   (trackStatus?["bufferStart"] as? NSNumber)?.floatValue ?? 0.0,
                   (trackStatus?["bufferStart"] as? NSNumber)?.floatValue ?? 0.0 + (trackStatus?["bufferEnd"] as? NSNumber)!.floatValue ,
                   (trackStatus?["bufferPercent"] as? NSNumber)?.floatValue ?? 0.0, name ?? ""
            )
        )

        onStatus(.rmxstatus_BUFFERING, trackId: playerItem?.trackId, param: trackStatus)

        if (trackStatus?["bufferPercent"] as? NSNumber)?.floatValue ?? 0.0 >= 100.0 {
            onStatus(.rmxstatus_LOADED, trackId: playerItem?.trackId, param: trackStatus)
        }
    }

    ///
    /// Status utilities
    ///
    /// These provide the statis objects and data for the player items when they update.
    ///
    /// It is largely this data that is actually reported to the consumers.

    // Not really needed, the dicts do this themselves but, blah.
    func getNumberFor(_ str: String?) -> NSNumber? {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = NSLocale.current
        return f.number(from: str ?? "")
    }

    func getStatusItem(_ playerItem: AudioTrack?) -> [String : Any]? {
        guard let currentItem = playerItem ?? avQueuePlayer.currentAudioTrack else {
            return nil
        }

        let bufferInfo = getTrackBufferInfo(currentItem)
        var position = getTrackCurrentTime(currentItem)
        let duration = (bufferInfo?["duration"] as? NSNumber)?.floatValue ?? 0.0

        // Correct this value here, so that playbackPercent is not set to INFINITY
        if position.isNaN || position.isInfinite {
            position = 0.0
        }

        let playbackPercent = duration > 0 ? (position / duration) * 100.0 : 0.0

        var status: String
        switch currentItem.status {
        case .readyToPlay:
            status = "ready"
        case .failed:
            status = "error"
        default:
            status = "unknown"
        }

        if avQueuePlayer.currentItem == currentItem {
            if isStalled {
                status = "stalled"
            } else if avQueuePlayer.rate != 0.0 {
                status = "playing"

                if position <= 0 && (bufferInfo?["bufferPercent"] as? NSNumber)?.floatValue ?? 0.0 == 0.0 {
                    status = "loading"
                }
            } else {
                status = "paused"
            }
        }

        return [
            "trackId": currentItem.trackId ?? "",
            "isStream": currentItem.isStream ? NSNumber(value: 1) : NSNumber(value: 0),
            "currentIndex": NSNumber(value: avQueuePlayer.currentIndex() ?? 0),
            "status": status,
            "currentPosition": NSNumber(value: position),
            "duration": NSNumber(value: duration),
            "playbackPercent": NSNumber(value: playbackPercent),
            "bufferPercent": NSNumber(value: (bufferInfo?["bufferPercent"] as? NSNumber)?.floatValue ?? 0.0),
            "bufferStart": NSNumber(value: (bufferInfo?["start"] as? NSNumber)?.floatValue ?? 0.0),
            "bufferEnd": NSNumber(value: (bufferInfo?["end"] as? NSNumber)?.floatValue ?? 0.0)
        ]
    }

    func getTrackCurrentTime(_ playerItem: AudioTrack?) -> Float {
        guard let currentItem = playerItem ?? avQueuePlayer.currentAudioTrack else {
            return 0
        }

        if !CMTIME_IS_INDEFINITE(currentItem.currentTime()) && CMTIME_IS_VALID(currentItem.currentTime()) {
            return Float(CMTimeGetSeconds(currentItem.currentTime()))
        } else {
            return 0
        }
    }

    func getTrackBufferInfo(_ playerItem: AudioTrack?) -> [String : Any]? {
        guard let playerItem = playerItem, !CMTIME_IS_INDEFINITE(playerItem.duration) else {
            return [
                "start": NSNumber(value: 0.0),
                "end": NSNumber(value: 0.0),
                "bufferPercent": NSNumber(value: 0.0),
                "duration": NSNumber(value: 0.0)
            ]
        }

        let duration = Float(CMTimeGetSeconds(playerItem.duration))
        let timeRanges = playerItem.loadedTimeRanges

        guard !timeRanges.isEmpty else {
            return [
                "start": NSNumber(value: 0.0),
                "end": NSNumber(value: 0.0),
                "bufferPercent": NSNumber(value: 0.0),
                "duration": NSNumber(value: duration)
            ]
        }

        let timerange = timeRanges[0].timeRangeValue
        let start = Float(CMTimeGetSeconds(timerange.start))
        let rangeEnd = Float(CMTimeGetSeconds(timerange.duration))
        let bufferPercent = (rangeEnd / duration) * 100.0

        return [
            "start": NSNumber(value: start),
            "end": NSNumber(value: rangeEnd),
            "bufferPercent": NSNumber(value: bufferPercent),
            "duration": NSNumber(value: duration)
        ]
    }

    // MARK: - plugin initialization

    ///
    /// Object initialization. Mostly boring plumbing to initialize the objects and wire everything up.
    func initializeMPCommandCenter() {
        if !commandCenterRegistered {
            let commandCenter = MPRemoteCommandCenter.shared()
            commandCenter.playCommand.isEnabled = true
            commandCenter.playCommand.addTarget(self, action: #selector(play(_:)))
            commandCenter.pauseCommand.isEnabled = true
            commandCenter.pauseCommand.addTarget(self, action: #selector(pause(_:)))
            commandCenter.nextTrackCommand.isEnabled = true
            commandCenter.nextTrackCommand.addTarget(self, action: #selector(nextTrackEvent(_:)))
            commandCenter.previousTrackCommand.isEnabled = true
            commandCenter.previousTrackCommand.addTarget(self, action: #selector(prevTrackEvent(_:)))
            commandCenter.togglePlayPauseCommand.isEnabled = true
            commandCenter.togglePlayPauseCommand.addTarget(self, action: #selector(togglePlayPauseTrackEvent(_:)))
            commandCenter.changePlaybackPositionCommand.isEnabled = true
            commandCenter.changePlaybackPositionCommand.addTarget(self, action: #selector(changedThumbSlider(onLockScreen:)))

            commandCenterRegistered = true
        }
    }

    func findTrackIndex(byId trackId: String?, _ tracks: [AudioTrack]) -> [String: Any]? {
        let trackInformation: (Int, AudioTrack)? = tracks
            .enumerated()
            .first(where: { _, track in
                track.trackId == trackId
            })

        guard
            let index = trackInformation?.0,
            let track = trackInformation?.1
        else {
            return nil
        }

        return [
            "track": track,
            "index": NSNumber(value: index)
        ]
    }

    func findTrack(byId trackId: String?) -> [String: Any]? {
        let trackInformation: (Int, AudioTrack)? = avQueuePlayer.queuedAudioTracks
            .enumerated()
            .first(where: { _, track in
                track.trackId == trackId
            })

        guard
            let index = trackInformation?.0,
            let track = trackInformation?.1
        else {
            return nil
        }

        return [
            "track": track,
            "index": NSNumber(value: index)
        ]
    }

    private func isAlreadyQueued(_ item: AudioTrack) -> Bool {
        guard let trackId = item.trackId, !trackId.isEmpty else {
            return false
        }
        return avQueuePlayer.queuedAudioTracks.contains { $0.trackId == trackId }
    }

    /// Registers the KVO + NotificationCenter observers for a track, without emitting any status
    /// event. Used both by addTrackObservers (a genuinely new track) and by callers that need to
    /// re-point observers at a single swapped-in track (e.g. replaceItem) without re-announcing
    /// every other still-current track in the queue.
    private func registerTrackObservers(_ playerItem: AudioTrack?) {
        let options: NSKeyValueObservingOptions = [.old, .new]
        playerItem?.addObserver(self, forKeyPath: "status", options: options, context: nil)
        playerItem?.addObserver(self, forKeyPath: "duration", options: options, context: nil)
        playerItem?.addObserver(self, forKeyPath: "loadedTimeRanges", options: options, context: nil)

        // We don't need this one because we get the currentItem notification from the queue.
        // But we will wire it up anyway...
        let listener = NotificationCenter.default
        listener.addObserver(self, selector: #selector(playerItemDidReachEnd(_:)), name: .AVPlayerItemDidPlayToEndTime, object: playerItem)
        // Subscribe to the AVPlayerItem's PlaybackStalledNotification notification.
        listener.addObserver(self, selector: #selector(itemStalledPlaying(_:)), name: .AVPlayerItemPlaybackStalled, object: playerItem)
    }

    func addTrackObservers(_ playerItem: AudioTrack?) {
        registerTrackObservers(playerItem)
        onStatus(.rmxstatus_ITEM_ADDED, trackId: playerItem?.trackId, param: playerItem?.toDict())
    }

    @objc func queueCleared(_ notification: Notification?) {
        isReplacingItems = false // is this necessary ?
        print("RmxAudioPlayer, queuePlayerCleared")
        onStatus(.rmxstatus_PLAYLIST_CLEARED, trackId: "INVALID", param: nil)
    }

    func removeTrackObservers(_ playerItem: AudioTrack?) {
        avQueuePlayer.removeTrackObservers(playerItem)
    }

    /// Drops NotificationCenter and KVO observers so a replaced item can deallocate.
    private func unregisterTrackObservers(_ playerItem: AudioTrack) {
        removeTrackObservers(playerItem)
        playerItem.removeObserver(self, forKeyPath: "status")
        playerItem.removeObserver(self, forKeyPath: "duration")
        playerItem.removeObserver(self, forKeyPath: "loadedTimeRanges")
    }

    func activateAudioSession() {
        let avSession = AVAudioSession.sharedInstance()

        // Match the video plugin: `.playback` uses the speaker and ignores the Ring/Silent
        // switch. `.playAndRecord` routed to the earpiece (or went silent when muted), so
        // FairPlay video looked fine while catalog listen appeared broken.
        do {
            try avSession.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP])
        } catch {
            print("Error setting category! \(error.localizedDescription)")
            do {
                try avSession.setCategory(.playback, options: [.allowBluetoothA2DP])
            } catch {
                print("Error setting playback category! \(error.localizedDescription)")
            }
        }

        do {
            // Activate the session (will activate if not active, or update if already active)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            print("Could not activate audio session. \(error.localizedDescription)")
        }
    }

    /// Register the listener for pause and resume events.
    func observeLifeCycle() {
        let listener = NotificationCenter.default

        // We do need these.
        listener.addObserver(self, selector: #selector(handleAudioSessionInterruption(_:)), name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance())

        // Listen to when the queue player tells us it emptied the items list
        listener.addObserver(self, selector: #selector(queueCleared(_:)), name: NSNotification.Name(AVBidirectionalQueueCleared), object: avQueuePlayer)
    }

    /// Classify an `AVPlayerItem` failure for JS. The distinction that matters to consumers is
    /// retry-able (`rmxerr_NETWORK` - the source is fine, the connection wasn't) versus not
    /// (`rmxerr_DECODE` / `rmxerr_NONE_SUPPORTED` - retrying the same URL fails the same way),
    /// see issue #143. Previously every failure was reported as `rmxerr_DECODE`.
    static func errorType(for error: NSError) -> RmxAudioErrorType {
        // AVFoundation wraps the transport failure; the URL error is on the underlying error.
        let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError
        for candidate in [error, underlying].compactMap({ $0 }) {
            if candidate.domain == NSURLErrorDomain || candidate.domain == NSPOSIXErrorDomain {
                return .rmxerr_NETWORK
            }
        }

        if error.domain == AVFoundationErrorDomain {
            switch error.code {
            case AVError.Code.decodeFailed.rawValue,
                 AVError.Code.failedToParse.rawValue,
                 AVError.Code.fileFormatNotRecognized.rawValue:
                return .rmxerr_DECODE
            default:
                return .rmxerr_NONE_SUPPORTED
            }
        }

        return .rmxerr_NONE_SUPPORTED
    }

    func createError(withCode code: RmxAudioErrorType, message: String?) -> [String : Any]? {
        [
            "code": NSNumber(value: code.rawValue),
            "message": message ?? ""
        ]
    }

    /// DRM session errors surface via the existing `status` channel's `value.error`,
    /// a typed discriminator string -- mirrors Android's `OnStatusCallback.createDrmError`.
    func createDrmError(_ typedError: String) -> [String: Any] {
        [
            "code": NSNumber(value: RmxAudioErrorType.rmxerr_NONE_SUPPORTED.rawValue),
            "message": "",
            "error": typedError
        ]
    }

    /// Reports a DRM session error for `trackId` on the existing `status` channel
    /// (`rmxstatus_ERROR`), for a `AudioTrack` DRM session opened via `AudioDrm`.
    func reportDrmError(trackId: String, error: String) {
        onStatus(.rmxstatus_ERROR, trackId: trackId, param: createDrmError(error))
    }

    /// Offline items whose provider `state` is `expired` never play: emit the existing DRM
    /// `expired` error and do not start playback. Streaming items are unchanged.
    @discardableResult
    func refuseIfOfflineExpired(_ track: AudioTrack?) -> Bool {
        guard let downloadId = track?.downloadId else { return false }
        guard let provider = AudioOffline.getProvider() else { return false }
        guard AudioOffline.stateOf(provider, downloadId: downloadId) == AudioOffline.stateExpired else {
            return false
        }
        avQueuePlayer.pause()
        reportDrmError(trackId: track?.trackId ?? downloadId, error: AudioDrm.errorExpired)
        return true
    }

    func onStatus(_ what: RmxAudioStatusMessage, trackId: String?, param: [String:Any]?) {
        if what == .rmxstatus_PLAYBACK_POSITION && !isWebViewActive {
            return
        }

        var status: [String : Any] = [:]
        status["msgType"] = NSNumber(value: what.rawValue)
        // in the error case contains a dict with "code" and "message", otherwise a NSNumber
        if let param = param {
            status["value"] = param
        }
        status["trackId"] = trackId ?? ""

        var dict: [String : Any] = [:]
        dict["action"] = "status"
        dict["status"] = status

        statusUpdater?.onStatus(dict)
    }

    /// Cleanup
    func deregisterMusicControlsEventListener() {
        let commandCenter = MPRemoteCommandCenter.shared()
        commandCenter.playCommand.removeTarget(self)
        commandCenter.pauseCommand.removeTarget(self)
        commandCenter.nextTrackCommand.removeTarget(self)
        commandCenter.previousTrackCommand.removeTarget(self)
        commandCenter.togglePlayPauseCommand.removeTarget(self)
        commandCenter.changePlaybackPositionCommand.isEnabled = false
        commandCenter.changePlaybackPositionCommand.removeTarget(self, action: nil)

        commandCenterRegistered = false
    }

    func onReset() {
        // Override to cancel any long-running requests when the WebView navigates or refreshes.
        releaseResources()
    }

    func releaseResources() {
        if let playbackTimeObserver = playbackTimeObserver {
            avQueuePlayer.removeTimeObserver(playbackTimeObserver)
        }
        playbackTimeObserver = nil

        // Remove the queue-level KVO observers added in initialize() so that a subsequent
        // initialize() call does not crash with a duplicate-observer exception.
        if kvoObserversRegistered {
            avQueuePlayer.removeObserver(self, forKeyPath: "currentItem")
            avQueuePlayer.removeObserver(self, forKeyPath: "rate")
            avQueuePlayer.removeObserver(self, forKeyPath: "timeControlStatus")
            kvoObserversRegistered = false
        }

        deregisterMusicControlsEventListener()
        // commandCenterRegistered is already reset inside deregisterMusicControlsEventListener()

        removeAllTracks()

        isWaitingToStartPlayback = false
    }

    // MARK: - video handoff

    private var lastKnownHandoffPosition: Float = 0
    /// Track id at video open — AVQueuePlayer can advance while video owns the session.
    private var handoffPinnedTrackId: String?

    func prepareForVideoHandoff() {
        pauseCommand(false)
        // Capture position after pausing so lastKnownHandoffPosition reflects the
        // true stopped head, not a value that may have ticked during the pause call.
        if let track = avQueuePlayer.currentAudioTrack {
            lastKnownHandoffPosition = getTrackCurrentTime(track)
            handoffPinnedTrackId = track.trackId
        } else {
            lastKnownHandoffPosition = 0
            handoffPinnedTrackId = nil
        }
        // Freeze queue: HLS item failure while paused still triggers .advance otherwise.
        avQueuePlayer.actionAtItemEnd = .none
        print("prepareForVideoHandoff: pinned=\(handoffPinnedTrackId ?? "nil") actionAtItemEnd=none")
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            print("prepareForVideoHandoff: setActive(false) failed: \(error.localizedDescription)")
        }
    }

    /// Completes with `true` when native handled seek (and play when requested) so JS can skip redundant seek/play.
    func resumeAfterVideoHandoff(
        position: Float,
        prewarm: Bool = false,
        play: Bool = false,
        completion: @escaping (Bool) -> Void
    ) {
        lastKnownHandoffPosition = position
        if prewarm {
            completion(false)
            return
        }
        avQueuePlayer.actionAtItemEnd = .advance
        let currentId = avQueuePlayer.currentAudioTrack?.trackId
        if let pinned = handoffPinnedTrackId, !pinned.isEmpty, currentId != pinned {
            print("resumeAfterVideoHandoff: restoring pinned=\(pinned) (was \(currentId ?? "nil"))")
            do {
                try selectTrack(id: pinned)
            } catch {
                print("resumeAfterVideoHandoff: selectTrack failed: \(error.localizedDescription)")
            }
        } else {
            print("resumeAfterVideoHandoff: pinned=\(handoffPinnedTrackId ?? "nil") current=\(currentId ?? "nil")")
        }
        handoffPinnedTrackId = nil
        // Always re-arm session after native video (AVPlayer teardown can briefly look like other audio).
        activateAudioSession()
        // Reset lastTrackId so the timeControlStatus KVO guard does not suppress the PLAYING
        // event on same-track non-index-0 resume. The guard `lastTrackId != trackId || isAtBeginning`
        // (where isAtBeginning = currentIndex() == 0) would silently drop the PLAYING transition
        // for any audio track at playlist index > 0, leaving JS stuck in PAUSED.
        lastTrackId = nil

        let item = avQueuePlayer.currentAudioTrack
        if item?.status != .readyToPlay {
            if position > 0 {
                item?.startPositionSeconds = Double(position)
            }
            if play {
                isWaitingToStartPlayback = true
                playCommand(false)
            }
            NSLog(
                "[Playlist] resumeAfterVideoHandoff: defer until readyToPlay pos=%.3f play=%d",
                position,
                play ? 1 : 0
            )
            completion(true)
            return
        }

        let finish: () -> Void = { [weak self] in
            guard let self = self else {
                completion(true)
                return
            }
            if play {
                self.playCommand(false)
                NSLog("[Playlist] resumeAfterVideoHandoff: seek-then-play at %.3f", position)
            } else {
                NSLog("[Playlist] resumeAfterVideoHandoff: seek-only at %.3f", position)
            }
            completion(true)
        }

        if position > 0 {
            let seekToTime = CMTimeMakeWithSeconds(Float64(position), preferredTimescale: 1000)
            avQueuePlayer.seek(to: seekToTime, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
                finish()
            }
        } else {
            finish()
        }
    }

    func getLastKnownPosition() -> Float {
        lastKnownHandoffPosition
    }

    func setWebViewActive(_ active: Bool) {
        isWebViewActive = active
    }

    func shouldEmitStatusToBridge(_ what: RmxAudioStatusMessage) -> Bool {
        if what == .rmxstatus_PLAYBACK_POSITION && !isWebViewActive {
            return false
        }
        return true
    }

    func emitPlaybackSnapshot() {
        guard let playerItem = avQueuePlayer.currentAudioTrack else { return }
        let trackStatus = getStatusItem(playerItem)
        onStatus(.rmxstatus_PLAYBACK_POSITION, trackId: playerItem.trackId, param: trackStatus)
    }
}
