import type {
    RmxAudioErrorType,
    RmxAudioStatusMessage,
} from './Constants';

/**
 * Callback function for the on(eventName) handlers
 */
export declare type AudioPlayerEventHandler = (args?: any) => void;

/**
 * @internal
 * The collection of event handlers currently held by the plugin
 */
export interface AudioPlayerEventHandlers {
    [key: string]: AudioPlayerEventHandler[]
}

export declare type PlaylistStatusChangeCallback = (data: PlaylistStatusChangeCallbackArg) => void;

export interface PlaylistStatusChangeCallbackArg {
    action: string;
    status: OnStatusCallbackData;
}

export interface AudioTrackOptions {
    playFromPosition: number;
    startPaused: boolean;
    retainPosition: boolean;
    playFromId: string;
}

/**
 * Options governing the overall behavior of the audio player plugin
 */
export interface AudioPlayerOptions {
    /**
     * Should the plugin's javascript dump the status message stream to the javascript console?
     */
    verbose?: boolean;
    /**
     * If true, when pausing a live stream, play will continue from the LIVE POSITION (e.g. the stream
     * jumps forward to the current point in time, rather than picking up where it left off when you paused).
     * If false, the stream will continue where you paused. The drawback of doing this is that when the audio
     * buffer fills, it will jump forward to the current point in time, cause a disjoint in playback.
     *
     * Default is true.
     */
    resetStreamOnPause?: boolean;
    /**
     * How long, in milliseconds, playback position may fail to advance while the player reports
     * it is playing before the plugin declares the track stalled and emits `RMXSTATUS_STALLED`
     * (issue #143). Each platform's native "playing" signal (Android ExoPlayer's
     * `playbackState`/`isPlaying`, iOS's `AVPlayerItemPlaybackStalledNotification`, the browser's
     * `waiting`/`stalled` events) can fail to fire on a mid-stream network loss, so all three
     * platforms poll actual position as a backstop and use this shared threshold for it.
     *
     * Default is 10000 (10s).
     */
    stallTimeoutMs?: number;
    /**
     * Further options for notifications
     */
    options?: NotificationOptions
}

export interface NotificationOptions {
    icon?: string;
}

/**
 * Options governing how the items are managed when using setPlaylistItems
 * to update the playlist. This is typically useful if you are retaining items
 * that were in the previous list.
 */
export interface PlaylistItemOptions {
    /**
     * If true, the plugin will continue playback from the current playback position after
     * setting the items to the playlist.
     */
    retainPosition?: boolean;
    /**
     * If retainPosition is true, this value will tell the plugin the exact time to start from,
     * rather than letting the plugin decide based on current playback.
     */
    playFromPosition?: number;
    /**
     * If retainPosition is true, this value will tell the plugin the uid of the "current" item to start from,
     * rather than letting the plugin decide based on current playback.
     */
    playFromId?: string;
    /**
     * If playback should immediately begin when calling setPlaylistItems on the plugin.
     * Default is false;
     */
    startPaused?: boolean;
}

/**
 * An audio track for playback by the playlist.
 */
export interface AudioTrack {
    /**
     * This item is a streaming asset. Make sure this is set to true for stream URLs,
     * otherwise you will get odd behavior when the asset is paused.
     *
     * This only affects pause/resume buffering behavior. It does not select how the source
     * is parsed - use `mimeType` for that.
     */
    isStream?: boolean;
    /**
     * trackId is optional and if not passed in, an auto-generated UUID will be used.
     */
    trackId?: string;
    /**
     * URL of the asset; can be local, a URL, or a streaming URL.
     * Relative web paths (`assets/...`) resolve against Capacitor `public/` on Android and iOS.
     * If the asset is a stream, make sure that isStream is set to true,
     * otherwise the plugin can't properly handle the item's buffer.
     */
    assetUrl: string;
    /**
     * Optional container hint for sources whose URL carries no usable file extension,
     * e.g. `'application/x-mpegURL'` for an HLS playlist served from an extensionless URL.
     *
     * Leave this unset for ordinary progressive sources - Android sniffs the content and
     * web reads the URL, both of which handle MP3/AAC/OGG streams without a hint. HLS is
     * detected automatically when the URL path ends in `.m3u8`.
     *
     * No-op on iOS, where AVFoundation determines the type itself.
     */
    mimeType?: string;
    /**
     * The local or remote URL to an image asset to be shown for this track.
     * If this is null, the plugin's default image is used.
     */
    albumArt?: string;
    /**
     * The track's artist
     */
    artist: string;
    /**
     * Album the track belongs to
     */
    album: string;
    /**
     * Title of the track
     */
    title: string;
    /**
     * Last known playback position to resume from, in seconds, when this track becomes
     * current via a native skip-to-next/previous (e.g. OS notification, headset button,
     * Android Auto/CarPlay, or the in-app Next/Previous buttons). Optional; defaults to 0.
     */
    startPosition?: number;
    /**
     * Optional DRM descriptor fields (API names). Android attaches Widevine, and iOS attaches
     * FairPlay, through a host-registered provider. Token URL, heartbeat URL, and
     * Bearer live on that provider, not here. Web still refuses items that set this.
     */
    drm?: AudioTrackDrmOptions;
    /**
     * Id of a completed offline download (see `startDownload`). The item plays from
     * the local download (Android cache / iOS `AVAssetDownload` asset) with the host provider's
     * offline licence; `assetUrl` is not used for playback. If the licence has expired, playback
     * is refused with the `expired` error. Web refuses items that set this.
     */
    downloadId?: string;
}

/** Lifecycle states of an offline download (`download` event and `listDownloads`). */
export type DownloadState = 'queued' | 'downloading' | 'completed' | 'failed' | 'expired';

/**
 * Error discriminators of offline downloads: the five DRM discriminators plus
 * `offlineDeviceLimit` (the user already holds offline licences on the maximum number of devices).
 */
export type DownloadError = AudioTrackDrmError | 'offlineDeviceLimit';

/** Payload of the `download` listener. */
export interface DownloadEvent {
    downloadId: string;
    state: DownloadState;
    /** 0..1 */
    progress: number;
    /** Set with `failed`, and with `expired` after a refused renewal. */
    error?: DownloadError;
}

/** One entry of `listDownloads`. */
export interface DownloadInfo {
    downloadId: string;
    state: DownloadState;
    /** 0..1 */
    progress: number;
    /** Licence expiry (epoch ms) from the host provider. `null` before the licence exists. */
    expiresAt: number | null;
    /** The host provider asks for a renewal soon. */
    needsRenewal: boolean;
}

export interface StartDownloadOptions {
    /** Stable id chosen by the app; also the id later set as `AudioTrack.downloadId`. */
    downloadId: string;
    /** HLS playlist (`audio.m3u8`). May be re-signed on a resumed start. Android reuses cached segments; iOS starts a new task and discards partial media. */
    url: string;
    /** Defaults to HLS (`application/x-mpegURL`). */
    mimeType?: string;
    /** Descriptor handed to the host provider's `acquire`. Omit for unpackaged (clear) HLS. */
    drm?: AudioTrackDrmOptions;
}

export interface DownloadIdOptions {
    downloadId: string;
}

export interface RenewDownloadOptions {
    downloadId: string;
    /** Descriptor handed to the host provider's `renew`. */
    drm?: AudioTrackDrmOptions;
}

/**
 * Optional playlist-item DRM fields. Names match the playback API and video plugin.
 * Token / heartbeat URLs and Bearer are supplied by the host provider (57.6).
 */
export interface AudioTrackDrmStreamLimit {
    mode?: string;
    renewalIntervalSeconds?: number;
    heartbeatIntervalSeconds?: number;
}

export interface AudioTrackDrmOptions {
    /**
     * Consumed by Android via the host-registered drm-kit Widevine provider; ignored on iOS
     * (FairPlay only — see `fairplayLicenseUrl`).
     */
    widevineLicenseUrl?: string;
    playbackSessionId?: string;
    renewalCredential?: string;
    streamLimit?: AudioTrackDrmStreamLimit;
    /**
     * Consumed by iOS via the host-registered drm-kit FairPlay provider; still
     * ignored on Android (Widevine only).
     */
    fairplayLicenseUrl?: string;
    /**
     * Consumed by iOS via the host-registered drm-kit FairPlay provider; still
     * ignored on Android (Widevine only).
     */
    fairplayCertificateUrl?: string;
    /** Catalog asset slug for `/drm-token`; must match this session, not DrmHost's last audio slug. */
    slug?: string;
}

/**
 * Exactly the five DRM error discriminators. Emitted on the existing `status`
 * channel as `value.error` (do not overload numeric `RmxAudioErrorType` 0–4).
 */
export type AudioTrackDrmError =
    | 'blockedByStreamLimit'
    | 'notEntitled'
    | 'expired'
    | 'network'
    | 'unknown';

/**
 * Encapsulates the fields you can pass to the plugin to remove a track.
 * You can either remove a track by its ID if you know it, or by index if you know it;
 * Index will be preferred if both index and ID are passed.
 */
export interface AudioTrackRemoval {
    /**
     * The track ID to remove
     */
    trackId?: string;
    /**
     * The index of a track to remove.
     */
    trackIndex?: number;
}

/**
 * Encapsulates the data received by an onStatus callback
 */
export interface OnStatusCallbackData {
    /**
     * The ID of this track. If the track is null or has completed, this value is "NONE"
     * If the playlist is completed, this value is "INVALID"
     */
    trackId: string;
    /**
     * The type of status update
     */
    msgType: RmxAudioStatusMessage;
    /**
     * The status payload. For all updates except ERROR, the data package is described by OnStatusCallbackUpdateData.
     * For Errors, the data is shaped as OnStatusErrorCallbackData
     */
    value: OnStatusCallbackUpdateData | OnStatusTrackChangedData | OnStatusErrorCallbackData;
}

/**
 * Reports information about the playlist state when a track changes.
 * Includes the new track, its index, and the state of the playlist.
 */
export interface OnStatusTrackChangedData {
    /**
     * The new track that has been selected. May be null if you are at the end of the playlist,
     * or the playlist has been emptied.
     */
    currentItem: AudioTrack;
    /**
     * The 0-based index of the new track. If the playlist has ended or been cleared, this will be -1.
     */
    currentIndex: number;
    /**
     * Indicates whether the playlist is now currently at the last item in the list.
     */
    isAtEnd: boolean;
    /**
     * Indicates whether the playlist is now at the first item in the list
     */
    isAtBeginning: boolean;
    /**
     * Indicates if there are additional playlist items after the current item.
     */
    hasNext: boolean;
    /**
     * Indicates if there are any items before this one in the playlist.
     */
    hasPrevious: boolean;
}

/**
 * Contains the current track status as of the moment an onStatus update event is emitted.
 */
export interface OnStatusCallbackUpdateData {
    /**
     * The ID of this track corresponding to this event. If the track is null or has completed, this value is "NONE".
     * This will happen when skipping to the beginning or end of the playlist.
     * If the playlist is completed, this value is "INVALID"
     */
    trackId: string;
    /**
     * Boolean indicating whether this is a streaming track.
     */
    isStream: boolean;
    /**
     * The current index of the track in the playlist.
     */
    currentIndex: number;
    /**
     * The current status of the track, as a string. This is used
     * to summarize the various event states that a track can be in; e.g. "playing" is true for any number
     * of track statuses. The Javascript interface takes care of this for you; this field is here only for reference.
     */
    status: 'unknown' | 'ready' | 'error' | 'playing' | 'loading' | 'paused';
    /**
     * Current playback position of the reported track.
     */
    currentPosition: number;
    /**
     * The known duration of the reported track. For streams or malformed MP3's, this value will be 0.
     */
    duration: number;
    /**
     * Progress of track playback, as a percent, in the range 0 - 100
     */
    playbackPercent: number;
    /**
     * Buffering progress of the track, as a percent, in the range 0 - 100
     */
    bufferPercent: number;
    /**
     * The starting position of the buffering progress. For now, this is always reported as 0.
     */
    bufferStart: number;
    /**
     * The maximum position, in seconds, of the track buffer. For now, only the buffer with the maximum
     * playback position is reported, even if there are other segments (due to seeking, for example).
     * Practically speaking you don't need to worry about that, as in both implementations the
     * minor gaps are automatically filled in by the underlying players.
     */
    bufferEnd: number;
}

/**
 * Represents an error reported by the onStatus callback.
 */
export interface OnStatusErrorCallbackData {
    /**
     * Error code
     */
    code: RmxAudioErrorType;
    /**
     * The error, as a message
     */
    message: string;
    /**
     * Typed DRM failure when the host provider reports one. Exactly one of
     * `blockedByStreamLimit` | `notEntitled` | `expired` | `network` | `unknown`.
     * Unknown strings are coerced to `unknown`. Not a new listener.
     */
    error?: AudioTrackDrmError;
}

/**
 * Function declaration for onStatus event handlers
 */
export declare type OnStatusCallback = (info: OnStatusCallbackData) => void;
