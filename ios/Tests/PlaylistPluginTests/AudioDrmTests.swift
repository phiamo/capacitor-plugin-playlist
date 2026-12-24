//
//  AudioDrmTests.swift
//  PlaylistPluginTests
//
//  Replaces the old `PlaylistDrm.notSupportedRefusal` coverage with `AudioDrm`
//  registry and typed-error coverage (mirrors `VideoDrmTests`) plus an `AudioTrack`
//  DRM-wiring test (mirrors `FullScreenVideoPlayerViewDrmWiringTests`) and direct
//  coverage of `PlaylistPlugin.drmNoProviderRejection(for:)`, the guard wired into
//  `setPlaylistItems`/`addItem`/`replaceItem`/`addAllItems`.
//

import AVFoundation
import Capacitor
import XCTest
@testable import PlaylistPlugin

@MainActor
final class AudioDrmTests: XCTestCase {

    override func tearDown() {
        AudioDrm.setProvider(nil)
        super.tearDown()
    }

    func test_getProvider_defaultIsNil() {
        XCTAssertNil(AudioDrm.getProvider())
    }

    func test_open_withoutDrm_isPlainPlayback() {
        let attempt = AudioDrm.open(nil, onError: nil)
        XCTAssertNil(attempt.failureCode)
        XCTAssertNil(attempt.session)
    }

    func test_open_drmWithoutProvider_isNoProvider() {
        let drm: JSObject = ["fairplayLicenseUrl": "https://license.example/fp"]
        let attempt = AudioDrm.open(drm, onError: nil)
        XCTAssertEqual(attempt.failureCode, AudioDrm.codeNoProvider)
        XCTAssertNil(attempt.session)
    }

    func test_open_withProvider_returnsSession() {
        let session = FakeAudioDrmSession()
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })
        let drm: JSObject = ["playbackSessionId": "sess-1"]
        let attempt = AudioDrm.open(drm, onError: nil)
        XCTAssertNil(attempt.failureCode)
        XCTAssertTrue((attempt.session as? FakeAudioDrmSession) === session)
    }

    func test_open_deadKitSession_isNoProvider() {
        let session = FakeAudioDrmSession()
        session.hasKitSession = false
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })
        let attempt = AudioDrm.open(["slug": "test-1"], onError: nil)
        XCTAssertEqual(attempt.failureCode, AudioDrm.codeNoProvider)
        XCTAssertNil(attempt.session)
    }

    func test_providerOnError_emitsTypedDiscriminator() {
        var errors: [String] = []
        AudioDrm.setProvider(FakeAudioDrmProvider { _, onError in
            let session = FakeAudioDrmSession()
            session.onError = onError
            return session
        })
        let attempt = AudioDrm.open([:]) { errors.append($0) }
        let session = attempt.session as? FakeAudioDrmSession
        session?.onError?(AudioDrm.errorNotEntitled)
        XCTAssertEqual(errors, [AudioDrm.errorNotEntitled])
    }

    func test_typedError_passesThroughKnownDiscriminators() {
        for value in [
            AudioDrm.errorBlockedByStreamLimit,
            AudioDrm.errorNotEntitled,
            AudioDrm.errorExpired,
            AudioDrm.errorNetwork,
            AudioDrm.errorUnknown,
            AudioDrm.errorOfflineDeviceLimit,
            AudioDrm.errorRateLimited,
        ] {
            XCTAssertEqual(AudioDrm.typedError(value), value)
        }
    }

    func test_typedError_coercesUnknownStrings() {
        XCTAssertEqual(AudioDrm.typedError("somethingElse"), AudioDrm.errorUnknown)
    }
}

@MainActor
final class AudioTrackDrmWiringTests: XCTestCase {

    override func tearDown() {
        AudioDrm.setProvider(nil)
        super.tearDown()
    }

    func test_drmSessionAttachedAndStartedWhenCurrent() {
        let session = FakeAudioDrmSession()
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })

        let track = AudioTrack.initWithDictionary([
            "trackId": "a",
            "assetUrl": "https://cdn.example/drm/audio.m3u8",
            "drm": ["playbackSessionId": "sess-1"]
        ])

        XCTAssertNotNil(track)
        XCTAssertTrue(session.attachedAsset === (track?.asset as? AVURLAsset),
                      "drmSession.attach(to:) must be called with the track's own asset")
        XCTAssertFalse(session.startCalled)
        track?.startDrmSessionIfNeeded()
        XCTAssertTrue(session.startCalled)
        XCTAssertTrue((track?.drmSession as? FakeAudioDrmSession) === session)
    }

    func test_deinitReleasesTheDrmSessionExactlyOnce() {
        let session = FakeAudioDrmSession()
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })

        var track: AudioTrack? = AudioTrack.initWithDictionary([
            "trackId": "a",
            "assetUrl": "https://cdn.example/drm/audio.m3u8",
            "drm": ["playbackSessionId": "sess-1"]
        ])
        XCTAssertNotNil(track)
        XCTAssertFalse(session.releaseCalled)

        track = nil
        XCTAssertTrue(session.releaseCalled)
        XCTAssertEqual(session.releaseCallCount, 1)
    }

    func test_deadKitSession_doesNotConstructTrack() {
        let session = FakeAudioDrmSession()
        session.hasKitSession = false
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })

        let track = AudioTrack.initWithDictionary([
            "trackId": "a",
            "assetUrl": "https://cdn.example/drm/audio.m3u8",
            "drm": ["playbackSessionId": "sess-1", "slug": "test-1"]
        ])

        XCTAssertNil(track)
    }

    func test_plainPlaybackWithoutDrmConstructsCleanly() {
        // No `drm` field: the track must build normally with a nil drmSession, and never touch
        // the registry even when a provider happens to be registered.
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in FakeAudioDrmSession() })

        let track = AudioTrack.initWithDictionary([
            "trackId": "a",
            "assetUrl": "https://example.com/a.mp3"
        ])

        XCTAssertNotNil(track)
        XCTAssertNil(track?.drmSession)
    }

    func test_drmWithoutProvider_constructsPlainTrack() {
        // No provider registered: AudioTrack must not crash -- the `noProvider` reject already
        // happened upstream in Plugin.swift; this is a defensive fallback.
        let track = AudioTrack.initWithDictionary([
            "trackId": "a",
            "assetUrl": "https://cdn.example/drm/audio.m3u8",
            "drm": ["playbackSessionId": "sess-1"]
        ])

        XCTAssertNotNil(track)
        XCTAssertNil(track?.drmSession)
    }

    func test_onDrmErrorClosure_receivesTrackIdAndTypedError() {
        let session = FakeAudioDrmSession()
        AudioDrm.setProvider(FakeAudioDrmProvider { _, onError in
            session.onError = onError
            return session
        })

        var reported: (trackId: String, error: String)?
        let track = AudioTrack.initWithDictionary(
            [
                "trackId": "track-1",
                "assetUrl": "https://cdn.example/drm/audio.m3u8",
                "drm": ["playbackSessionId": "sess-1"]
            ],
            onDrmError: { trackId, error in
                reported = (trackId, error)
            }
        )
        XCTAssertNotNil(track)

        session.onError?(AudioDrm.errorExpired)
        XCTAssertEqual(reported?.trackId, "track-1")
        XCTAssertEqual(reported?.error, AudioDrm.errorExpired)
    }
}

/// Matrix row "drm set, provider registered" / Error Handling: "Session errors surface via
/// existing status channel value.error, typed string" -- the `onDrmError` closure tests above
/// only verify the closure itself fires; this verifies it is wired all the way through
/// `RmxAudioPlayer.reportDrmError` to the real `status` channel (`rmxstatus_ERROR`), matching
/// `StallDetectionTests`' `RecordingStatusUpdater` pattern.
@MainActor
final class RmxAudioPlayerDrmErrorRoutingTests: XCTestCase {

    private final class RecordingStatusUpdater: StatusUpdater {
        private(set) var calls: [[String: Any]] = []
        func onStatus(_ data: [String: Any]) {
            calls.append(data)
        }
    }

    func test_playAndPause_areReportedToTheCurrentDrmSession() throws {
        let session = FakeAudioDrmSession()
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in session })
        defer { AudioDrm.setProvider(nil) }
        let file = try makeSilentAudioFile(seconds: 20)
        defer { try? FileManager.default.removeItem(at: file) }
        let track = try XCTUnwrap(AudioTrack.initWithDictionary([
            "trackId": "track-1",
            "assetUrl": file.absoluteString,
            "drm": ["playbackSessionId": "sess-1"]
        ]))
        let player = RmxAudioPlayer()
        player.initialize()
        player.setTracks([track], startIndex: 0, startPosition: 0)
        XCTAssertTrue(session.startCalled)
        XCTAssertEqual(session.playStates.last, false)

        player.playCommand(true)
        expectation(for: NSPredicate { _, _ in session.playStates.last == true }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)

        player.pauseCommand(true)
        expectation(for: NSPredicate { _, _ in session.playStates.last == false }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        player.releaseResources()
    }

    func test_reportDrmError_emitsTypedErrorOnStatusChannel() {
        let player = RmxAudioPlayer()
        let updater = RecordingStatusUpdater()
        player.statusUpdater = updater

        player.reportDrmError(trackId: "track-1", error: AudioDrm.errorBlockedByStreamLimit)

        XCTAssertEqual(updater.calls.count, 1)
        let status = updater.calls[0]["status"] as? [String: Any]
        XCTAssertEqual((status?["msgType"] as? NSNumber)?.intValue, RmxAudioStatusMessage.rmxstatus_ERROR.rawValue)
        XCTAssertEqual(status?["trackId"] as? String, "track-1")
        let value = status?["value"] as? [String: Any]
        XCTAssertEqual(value?["error"] as? String, AudioDrm.errorBlockedByStreamLimit)
    }
}

/// Direct coverage of `PlaylistPlugin.drmNoProviderRejection(for:)` -- the guard function
/// actually wired into `setPlaylistItems`/`addItem`/`replaceItem`/`addAllItems`. The behaviour
/// tests above exercise `AudioDrm` itself; this exercises the plugin-level helper those call
/// sites share.
@MainActor
final class PlaylistPluginDrmNoProviderRejectionTests: XCTestCase {

    override func tearDown() {
        AudioDrm.setProvider(nil)
        AudioOffline.setProvider(nil)
        super.tearDown()
    }

    func test_drmPresent_noProviderRegistered_rejects() {
        let plugin = PlaylistPlugin()
        let refusal = plugin.drmNoProviderRejection(for: [["drm": ["playbackSessionId": "sess-1"]]])
        XCTAssertEqual(refusal?.code, "noProvider")
        XCTAssertEqual(refusal?.message, "DRM provider is not registered")
    }

    func test_drmPresent_providerRegistered_returnsNil() {
        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in FakeAudioDrmSession() })
        let plugin = PlaylistPlugin()
        let refusal = plugin.drmNoProviderRejection(for: [["drm": ["playbackSessionId": "sess-1"]]])
        XCTAssertNil(refusal)
    }

    func test_drmAbsent_returnsNilRegardlessOfProviderState() {
        let pluginWithoutProvider = PlaylistPlugin()
        XCTAssertNil(pluginWithoutProvider.drmNoProviderRejection(for: [["trackId": "a"]]))

        AudioDrm.setProvider(FakeAudioDrmProvider { _, _ in FakeAudioDrmSession() })
        let pluginWithProvider = PlaylistPlugin()
        XCTAssertNil(pluginWithProvider.drmNoProviderRejection(for: [["trackId": "a"]]))
    }

    func test_explicitDrmNull_isTreatedAsAbsent() {
        let plugin = PlaylistPlugin()
        XCTAssertNil(plugin.drmNoProviderRejection(for: [["trackId": "a", "drm": NSNull()]]))
    }

    func test_downloadId_noOfflineProvider_rejects() {
        let plugin = PlaylistPlugin()
        let refusal = plugin.drmNoProviderRejection(for: [["downloadId": "dl-1", "assetUrl": ""]])
        XCTAssertEqual(refusal?.code, "noProvider")
        XCTAssertEqual(refusal?.message, "Offline provider is not registered")
    }

    func test_downloadId_offlineProviderRegistered_returnsNil() {
        AudioOffline.setProvider(FakeAudioOfflineProvider())
        let plugin = PlaylistPlugin()
        XCTAssertNil(plugin.drmNoProviderRejection(for: [["downloadId": "dl-1"]]))
    }

    func test_downloadId_doesNotRequireAudioDrmProvider() {
        AudioOffline.setProvider(FakeAudioOfflineProvider())
        let plugin = PlaylistPlugin()
        XCTAssertNil(plugin.drmNoProviderRejection(for: [[
            "downloadId": "dl-1",
            "drm": ["playbackSessionId": "sess-1"]
        ]]))
    }
}

// MARK: - Fakes

final class FakeAudioDrmProvider: AudioDrmProvider {
    let factory: (JSObject, @escaping (String) -> Void) -> AudioDrmSession

    init(_ factory: @escaping (JSObject, @escaping (String) -> Void) -> AudioDrmSession) {
        self.factory = factory
    }

    func open(_ drm: JSObject, onError: @escaping (String) -> Void) -> AudioDrmSession {
        factory(drm, onError)
    }
}

final class FakeAudioDrmSession: AudioDrmSession {
    var onError: ((String) -> Void)?
    var attachedAsset: AVURLAsset?
    var startCalled = false
    var playStates: [Bool] = []
    var releaseCalled = false
    var releaseCallCount = 0
    var hasKitSession = true

    func attach(to asset: AVURLAsset) {
        attachedAsset = asset
    }

    func start() {
        startCalled = true
    }

    func setPlaying(_ playing: Bool) {
        playStates.append(playing)
    }

    func release() {
        releaseCalled = true
        releaseCallCount += 1
    }
}
