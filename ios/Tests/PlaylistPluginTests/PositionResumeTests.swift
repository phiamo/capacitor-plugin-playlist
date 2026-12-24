import AVFoundation
import XCTest
@testable import PlaylistPlugin

func makeSilentAudioFile(seconds: Double) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).caf")
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1))
    let frames = AVAudioFrameCount(seconds * format.sampleRate)
    let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return url
}

@MainActor
private func makeTrackWithPosition(id: String, startPosition: Double? = nil) -> AudioTrack {
    var dict: [String: Any] = [
        "trackId": id,
        "assetUrl": "https://example.com/\(id).mp3",
        "artist": "Artist",
        "album": "Album",
        "title": "Title \(id)"
    ]
    if let startPosition = startPosition {
        dict["startPosition"] = startPosition
    }
    return AudioTrack.initWithDictionary(dict)!
}

/// Regression coverage for the "skip to track restarts at 0" bug: `AudioTrack` must carry a
/// per-track resume position parsed from JS, and `AVBidirectionalQueuePlayer` must select the
/// correct target track (whose stored position the caller then resumes from) when skipping,
/// rather than always landing on a track with a blanket-reset position.
@MainActor
final class PositionResumeTests: XCTestCase {

    // MARK: - AudioTrack parsing (mirrors the seconds convention used elsewhere in this plugin)

    func testInitWithDictionary_parsesStartPositionInSeconds() {
        let track = makeTrackWithPosition(id: "a", startPosition: 58.294)
        XCTAssertEqual(track.startPositionSeconds, 58.294, accuracy: 0.001)
    }

    func testInitWithDictionary_defaultsStartPositionToZero() {
        let track = makeTrackWithPosition(id: "a")
        XCTAssertEqual(track.startPositionSeconds, 0)
    }

    func testInitWithDictionary_rejectsNegativeStartPosition() {
        let track = makeTrackWithPosition(id: "a", startPosition: -5)
        XCTAssertEqual(track.startPositionSeconds, 0)
    }

    func testToDict_roundTripsStartPosition() {
        let track = makeTrackWithPosition(id: "a", startPosition: 12.5)
        let dict = track.toDict()
        XCTAssertEqual((dict?["startPosition"] as? NSNumber)?.doubleValue, 12.5)
    }

    // MARK: - Deferred resume

    /// `duration` and `status` shared one debounce, so a readyToPlay right after the duration was
    /// dropped and the track started at 0 instead of the deferred position.
    func testReadyToPlayRightAfterDuration_stillSeeksToTheDeferredPosition() throws {
        let file = try makeSilentAudioFile(seconds: 20)
        defer { try? FileManager.default.removeItem(at: file) }
        let track = try XCTUnwrap(AudioTrack.initWithDictionary(["trackId": "a", "assetUrl": file.absoluteString]))
        let player = RmxAudioPlayer()
        player.setTracks([track], startIndex: 0, startPosition: 0)
        expectation(for: NSPredicate { _, _ in track.status == .readyToPlay }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        RunLoop.main.run(until: Date().addingTimeInterval(1))

        track.startPositionSeconds = 7
        player.observeValue(forKeyPath: "duration", of: track, change: [:], context: nil)
        player.observeValue(forKeyPath: "status", of: track, change: [:], context: nil)

        expectation(for: NSPredicate { _, _ in abs(track.currentTime().seconds - 7) < 0.5 }, evaluatedWith: nil)
        waitForExpectations(timeout: 3)
        XCTAssertEqual(track.startPositionSeconds, 0)
        player.releaseResources()
    }

    // MARK: - AVBidirectionalQueuePlayer target selection

    private func makePlayer(trackIds: [String]) -> RmxAudioPlayer {
        let player = RmxAudioPlayer()
        player.addAllItems(trackIds.map { makeTrackWithPosition(id: $0) })
        return player
    }

    func testSetCurrentIndex_selectsTrackCarryingItsSavedPosition() {
        let player = makePlayer(trackIds: ["a", "b", "c"])
        player.avQueuePlayer.queuedAudioTracks[1].startPositionSeconds = 42

        player.avQueuePlayer.setCurrentIndex(1)

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")
        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.startPositionSeconds, 42)
    }

    func testPlayPreviousItem_targetsPriorTrackWithItsSavedPosition() {
        let player = makePlayer(trackIds: ["a", "b", "c"])
        player.avQueuePlayer.setCurrentIndex(1)
        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")

        // Seed "a"'s saved position now, after leaving it — setCurrentIndex's own leave-snapshot
        // already ran and would otherwise clobber a value seeded beforehand.
        player.avQueuePlayer.queuedAudioTracks[0].startPositionSeconds = 17

        player.avQueuePlayer.playPreviousItem()

        // Regression: this used to always land on position 0 regardless of the track's history.
        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "a")
        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.startPositionSeconds, 17)
    }

    // MARK: - Explicit JS selection vs. native-skip default (code-review follow-up)
    //
    // `setCurrentIndex` backs both the native-skip paths (`playPreviousItem`,
    // `advanceToNextItem`'s wraparound) and the explicit JS `playTrack`/`selectTrack` paths, which
    // must NOT implicitly resume at a track's saved position — that would diverge from Android's
    // `beginPlayback`, which always defaults to position 0 unless the caller supplies one
    // (`PlaylistPlugin.kt`'s `selectTrackByIndex`/`playTrackByIndex`: `call.getFloat("position", 0f)`).
    // Actual seek time isn't observable against an unloaded AVPlayerItem in this test target (no
    // existing test in this suite asserts on `currentTime()`), so these lock in track selection and
    // the API shape rather than the seek itself.

    func testSetCurrentIndex_defaultsDoNotImplyNativeSkipResume() {
        let player = makePlayer(trackIds: ["a", "b", "c"])
        player.avQueuePlayer.queuedAudioTracks[2].startPositionSeconds = 99

        player.avQueuePlayer.setCurrentIndex(2)

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "c")
    }

    func testAdvanceToNextItem_wraparoundStillSelectsFirstTrack() {
        let player = makePlayer(trackIds: ["a", "b"])
        player.avQueuePlayer.setCurrentIndex(1)
        player.avQueuePlayer.queuedAudioTracks[0].startPositionSeconds = 8

        player.avQueuePlayer.advanceToNextItem()

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "a")
        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.startPositionSeconds, 8)
    }

    func testSelectTrack_acceptsOptionalPositionOverride() throws {
        let player = makePlayer(trackIds: ["a", "b"])

        XCTAssertNoThrow(try player.selectTrack(index: 1, positionTime: 5))

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")
    }

    func testPlayTrack_explicitPositionIsWrittenOntoAnAlreadyQueuedTrack() throws {
        let player = makePlayer(trackIds: ["a", "b"])
        player.avQueuePlayer.setCurrentIndex(1)

        try player.playTrack("b", positionTime: 1170)

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")
        XCTAssertEqual(player.avQueuePlayer.queuedAudioTracks[1].startPositionSeconds, 1170, accuracy: 0.001)
    }

    func testPlayTrack_omittedPositionLeavesTheSavedHead() throws {
        let player = makePlayer(trackIds: ["a", "b"])
        player.avQueuePlayer.queuedAudioTracks[1].startPositionSeconds = 40
        player.avQueuePlayer.setCurrentIndex(1, completionHandler: { _ in }, resumeAtSavedPosition: true)

        try player.playTrack("b", positionTime: nil)

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")
        XCTAssertEqual(player.avQueuePlayer.queuedAudioTracks[1].startPositionSeconds, 40, accuracy: 0.001)
    }

    func testPlayTrack_explicitPositionOnADifferentQueuedTrack() throws {
        let player = makePlayer(trackIds: ["a", "b"])

        try player.playTrack("b", positionTime: 1170)

        XCTAssertEqual(player.avQueuePlayer.currentAudioTrack?.trackId, "b")
        XCTAssertEqual(player.avQueuePlayer.queuedAudioTracks[1].startPositionSeconds, 1170, accuracy: 0.001)
    }

    // MARK: - Actual seek target (captured directly, since AVPlayerItem.currentTime() doesn't
    // reflect a seek against an unloaded/unplayable asset — see the tests above, which only check
    // which track becomes current). `AudioTrack` is `final` and can't be subclassed to intercept
    // its own `seek()`, but the final, authoritative seek in `setCurrentIndex`/`advanceToNextItem`
    // is the *player-level* one (see the "not a typo" comments in AVBidirectionalQueuePlayer) —
    // capturable by subclassing the player itself.

    private final class SeekCapturingQueuePlayer: AVBidirectionalQueuePlayer {
        private(set) var capturedSeekTimes: [CMTime] = []

        override func seek(
            to time: CMTime,
            toleranceBefore: CMTime,
            toleranceAfter: CMTime,
            completionHandler: @escaping (Bool) -> Void
        ) {
            capturedSeekTimes.append(time)
            completionHandler(true)
        }
    }

    private func makeSeekCapturingPlayer(trackIds: [String]) -> SeekCapturingQueuePlayer {
        let tracks = trackIds.map { makeTrackWithPosition(id: $0) }
        let player = SeekCapturingQueuePlayer(items: [])
        player.appendItems(tracks)
        return player
    }

    func testSetCurrentIndex_defaultSeeksToZeroNotSavedPosition() {
        let player = makeSeekCapturingPlayer(trackIds: ["a", "b"])
        player.queuedAudioTracks[1].startPositionSeconds = 42

        player.setCurrentIndex(1)

        XCTAssertEqual(player.capturedSeekTimes.last?.seconds, 0)
    }

    func testSetCurrentIndex_resumeAtSavedPositionSeeksThere() {
        let player = makeSeekCapturingPlayer(trackIds: ["a", "b"])
        player.queuedAudioTracks[1].startPositionSeconds = 42

        player.setCurrentIndex(1, completionHandler: { _ in }, resumeAtSavedPosition: true)

        XCTAssertEqual(player.capturedSeekTimes.last?.seconds ?? -1, 42, accuracy: 0.001)
    }
}
