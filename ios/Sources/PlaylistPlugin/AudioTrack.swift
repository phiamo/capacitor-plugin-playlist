//  AudioTrack.swift
//  RmxAudioPlayer
//
//  Created by codinronan on 3/29/18.
//

import AVFoundation
import Capacitor

final class AudioTrack: AVPlayerItem {
    var isStream = false
    var trackId: String?
    var assetUrl: URL?
    var albumArt: URL?
    var artist: String?
    var album: String?
    var title: String?
    /// Id of a completed offline download. When set, the item plays the local asset
    /// with the host provider's offline licence; `assetUrl` is unused for playback.
    var downloadId: String?
    /// Last known playback position for this track, in seconds. Seeded from the JS-supplied
    /// `startPosition` at construction, and kept fresh by `AVBidirectionalQueuePlayer` whenever
    /// the player skips away from this track, so a later skip back within the same session
    /// resumes correctly instead of restarting at 0.
    var startPositionSeconds: Double = 0
    /// JS stands in with this URL until the track is selected. It must never become an
    /// AVQueuePlayer item: the player preloads the next item and the load fails on device.
    var isQueuedPlaceholder: Bool {
        assetUrl?.host?.lowercased() == "localhost" && assetUrl?.path == "/queued"
    }
    /// host-registered FairPlay session, opened via the registered `AudioDrm`
    /// provider before this track's `AVURLAsset` is used to construct the track. `nil` for plain
    /// (non-DRM) playback. Released in `deinit` so any removal path (`removeItem`/`removeItems`/
    /// `clearAllItems`/`releaseResources`/`replaceItem`'s old-track path) releases exactly once
    /// via ARC.
    var drmSession: AudioDrmSession?
    private var drmSessionStarted = false

    func startDrmSessionIfNeeded() {
        guard let session = drmSession, !drmSessionStarted else { return }
        session.start()
        drmSessionStarted = true
    }

    class func initWithDictionary(
        _ trackInfo: [String: Any]?,
        onDrmError: ((_ trackId: String, _ error: String) -> Void)? = nil
    ) -> AudioTrack? {
        guard
            let trackInfo = trackInfo,
            let trackId = trackInfo["trackId"] as? String,
            !trackId.isEmpty
        else {
            return nil
        }

        let downloadId = Self.parseDownloadId(trackInfo)
        let assetUrl = Self.resolveAssetURL(trackInfo, downloadId: downloadId)
        guard let assetUrl else {
            return nil
        }

        // Build an explicit AVURLAsset so a registered DRM session can be attached before any
        // AVPlayerItem is constructed from it -- AVPlayerItem(url:)'s implicit
        // asset can't be attached to ahead of time. Offline items call `attachOffline` first
        // (FairPlay binds to the asset; empty `assetUrl` is ok).
        let asset = AVURLAsset(url: assetUrl)
        var openedSession: AudioDrmSession?
        if let downloadId, OfflineDownloads.shared.isProtected(downloadId) {
            let expired = AudioOffline.getProvider().map {
                AudioOffline.stateOf($0, downloadId: downloadId) == AudioOffline.stateExpired
            } ?? false
            if !expired {
                AudioOffline.attachOffline(downloadId: downloadId, asset: asset)
                // After the key session is attached — preloading first drops the request.
                asset.resourceLoader.preloadsEligibleContentKeys = true
            }
        } else if let drm = trackInfo["drm"] as? JSObject {
            let attempt = AudioDrm.open(drm) { error in
                onDrmError?(trackId, error)
            }
            if AudioDrm.getProvider() != nil && attempt.session == nil {
                return nil
            }
            if let session = attempt.session {
                session.attach(to: asset)
                openedSession = session
            }
        }

        let track = AudioTrack(asset: asset)
        track.drmSession = openedSession
        // Local FairPlay packages must not fall back to the CDN when the radio is off.
        track.canUseNetworkResourcesForLiveStreamingWhilePaused = downloadId == nil

        // Accept common JS representations.
        if let isStream = trackInfo["isStream"] as? Bool {
            track.isStream = isStream
        } else if let isStreamNum = trackInfo["isStream"] as? NSNumber {
            track.isStream = isStreamNum.boolValue
        } else if let isStreamStr = trackInfo["isStream"] as? NSString {
            track.isStream = isStreamStr.boolValue
        }
        
        if let albumArt = trackInfo["albumArt"] as? String,
           !albumArt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            track.albumArt = CapacitorPublicAsset.resolve(albumArt)
        }
        
        track.trackId = trackId
        track.assetUrl = assetUrl
        track.downloadId = downloadId
        if let downloadId {
            let exists = FileManager.default.fileExists(atPath: assetUrl.path)
            NSLog("AudioTrack downloadId=%@ path=%@ exists=%@", downloadId, assetUrl.path, exists ? "yes" : "NO")
        }
        track.artist = trackInfo["artist"] as? String
        track.album = trackInfo["album"] as? String
        track.title = trackInfo["title"] as? String

        // Accept common JS representations, same as isStream above.
        if let startPosition = trackInfo["startPosition"] as? Double {
            track.startPositionSeconds = max(0, startPosition)
        } else if let startPositionNum = trackInfo["startPosition"] as? NSNumber {
            track.startPositionSeconds = max(0, startPositionNum.doubleValue)
        }

        return track
    }

    func toDict() -> [String : Any]? {
        var info: [String: Any] = [
            "isStream": NSNumber(value: isStream),
            "trackId": trackId ?? "",
            "assetUrl": assetUrl?.absoluteString ?? "",
            "albumArt": albumArt?.absoluteString ?? "",
            "artist": artist ?? "",
            "album": album ?? "",
            "title": title ?? "",
            "startPosition": NSNumber(value: startPositionSeconds)
        ]
        if let downloadId {
            info["downloadId"] = downloadId
        }
        return info
    }

    private class func parseDownloadId(_ trackInfo: [String: Any]) -> String? {
        guard let raw = trackInfo["downloadId"] else { return nil }
        if raw is NSNull { return nil }
        let id = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return id.isEmpty ? nil : id
    }

    private class func resolveAssetURL(_ trackInfo: [String: Any], downloadId: String?) -> URL? {
        if let downloadId {
            if let local = OfflineDownloads.shared.localAssetURL(downloadId) {
                return local
            }
            print("AudioTrack: downloadId=\(downloadId) has no localAssetURL")
        }
        if let assetUrlString = trackInfo["assetUrl"] as? String,
           !assetUrlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return CapacitorPublicAsset.resolve(assetUrlString)
        }
        return nil
    }

    deinit {
        drmSession?.release()
    }
}
