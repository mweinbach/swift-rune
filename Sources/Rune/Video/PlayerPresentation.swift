import Foundation

/// The video and audio entry points share a single playback handle.
public typealias Video = Player

public extension Player {
    static func file(_ url: URL, playing: Bool = false, looping: Bool = false, muted: Bool = true,
                     volume: Float = 1, rate: Float = 1) -> Player {
        Player(MediaRequest(source: url.isFileURL ? .file(url) : .url(url), playing: playing, looping: looping,
                            muted: muted, volume: volume, rate: rate))
    }

    static func url(_ url: URL, playing: Bool = false, looping: Bool = false, muted: Bool = true,
                    volume: Float = 1, rate: Float = 1) -> Player {
        Player(MediaRequest(source: .url(url), playing: playing, looping: looping, muted: muted,
                            volume: volume, rate: rate))
    }

    static func audio(_ url: URL, playing: Bool = false, looping: Bool = false, muted: Bool = false,
                      volume: Float = 1, rate: Float = 1) -> Player {
        audio(url.isFileURL ? .file(url) : .url(url), playing: playing, looping: looping,
              muted: muted, volume: volume, rate: rate)
    }

    static func request(_ url: URL) -> MediaRequest {
        MediaRequest(source: url.isFileURL ? .file(url) : .url(url))
    }
}

/// WebVTT tracks, browser element access and system picture-in-picture
/// controls for a Player. Unsupported hosts return nil or false.
public extension Player {
    var muted: Bool { isMuted }
    var looping: Bool { isLooping }

    /// Browser element identifier. Pass this value to the mounted app's
    /// mediaElement(id) method to obtain the HTMLVideoElement or HTMLAudioElement.
    var jsElement: UInt32? { webPlayback?.createElement() }

    @discardableResult
    func addTextTrack(_ url: String, language: String, label: String? = nil) -> UInt64? {
        webPlayback?.addTextTrack(url, language: language, label: label)
    }

    @discardableResult
    func replaceTextTrack(_ id: UInt64, url: String, language: String, label: String? = nil) -> Bool {
        webPlayback?.replaceTextTrack(id, url: url, language: language, label: label) ?? false
    }

    @discardableResult
    func removeTextTrack(_ id: UInt64) -> Bool { webPlayback?.removeTextTrack(id) ?? false }
    func clearTextTracks() { webPlayback?.clearTextTracks() }

    @discardableResult
    func selectTextTrack(_ id: UInt64?) -> Bool { webPlayback?.selectTextTrack(id) ?? false }
    var activeTextTrack: UInt64? { webPlayback?.activeTextTrack }
    var activeTextCues: [String] { webPlayback?.activeTextCues ?? [] }
    var activeTextCue: String? { webPlayback?.activeTextCue }
    #if os(macOS) && canImport(AVKit)
    var canEnterPictureInPicture: Bool { canEnterNativePictureInPicture }
    func requestPictureInPicture() { requestNativePictureInPicture(true) }
    func exitPictureInPicture() { requestNativePictureInPicture(false) }
    var isPictureInPicture: Bool { nativePictureInPictureActive }
    #else
    var canEnterPictureInPicture: Bool { webPlayback?.canEnterPictureInPicture ?? false }
    func requestPictureInPicture() { webPlayback?.requestPiP(true) }
    func exitPictureInPicture() { webPlayback?.requestPiP(false) }
    var isPictureInPicture: Bool { webPlayback?.isPictureInPicture ?? false }
    #endif
    func setPiPNativeCaptions(_ show: Bool) { webPlayback?.setPiPNativeCaptions(show) }
    var pipNativeCaptions: Bool { webPlayback?.pipNativeCaptions ?? false }
}
