#if canImport(CRuneMedia)
import Foundation
import Testing
@testable import Rune

@Suite("Media Foundation targets and byte streams")
struct WindowsMediaSourceTests {
    @Test func diskTargetsOnlyAdmitDirectMediaContainers() throws {
        for ext in ["mp4", "m4v", "mp4v", "mov", "webm", "mkv", "mk3d", "avi", "wmv",
                    "mpg", "mpeg", "mp2v", "m2t", "m2ts", "mts", "ts", "tts", "vob", "mod", "tod",
                    "3gp", "3g2", "3gp2", "3gpp", "uvu", "ogv", "mp3", "mpa", "m4a", "aac",
                    "adt", "adts", "ac3", "ec3", "amr", "wav", "aif", "aiff", "flac", "ogg",
                    "oga", "opus", "mka", "weba", "wma"] {
            let path = "X:/media/my song.\(ext.uppercased())"
            #expect(try WindowsMediaSource.validateLocalPath(path, absolute: true) == ext)
            #expect(try WindowsMediaSource.validateLocalPath("..\\folder/./a.\(ext)") == ext)
        }
        for ext in ["url", "lnk", "asx", "wax", "wvx", "wmx", "wpl", "m3u", "m3u8", "pls",
                    "qtl", "ram", "smil", "smi", "sami", "nsc", "xspf", "mpd", "ism", "isml", "f4m", "sdp"] {
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.validateLocalPath("C:/clip.mp4.\(ext)") }
        }
        #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.validateLocalPath("dir/clip.mp4", absolute: true) }
    }

    @Test func networkNamespacesAlternateDataStreamsAndDeviceAliasesAreRejected() {
        for path in ["", "   ", "C:a.mp4", "C:/foo:bar.mp4", "/server:99/a.mp4", "1:/a.mp4", "cd:/a.mp4",
                     "//host/share/clip.mov", "\\\\host\\video.mp4", "\\\\?\\C:\\video.mp4", "  \\/host/video.mp4",
                     " /\\host/video.mp4", "\\??\\C:\\video.mp4", "\\\\.\\D:\\video.mp4", "file:///C:/a.mp4",
                     "https://host/a.mp4", "mms:foo.mp4", "rtsp://host/clip.m4v", "C:/a\0.mp4", "C:/a\nb.mp4",
                     "C:/bad /a.mp4", "C:/folder./a.mp4", "file?.mp4", "*.mp4", "movie.mp4 ", "movie.mp4/"] {
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.validateLocalPath(path) }
        }
        for alias in ["con", "Nul", "AUX", "pRn", "ConOut$", "CONIN$", "clock$", "com¹", "LpT²", "COM³",
                      "LPT8", "COM1", "COM9", "lpt1", "nul   ", "nul .extra", "COM9 .avi"] {
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.validateLocalPath("C:/\(alias)/a.mp4") }
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.validateLocalPath("D:/\(alias).mp4") }
        }
    }

    @Test func fileURLDecodingCannotIntroduceNetworkAccess() throws {
        for url in ["FILE:///x:/Media/A%20B.mp4", "file://LOCALHOST/x%3a/Media/A%20B.mp4"] {
            #expect(try WindowsMediaSource.parseFileURL(url) == "x:\\Media\\A B.mp4")
        }
        for url in ["file:/a.mp4", "file://host/a.mp4", "file:////host/a.mp4", "file:///%2Fhost/a.mp4",
                    "file:///%5c%5Chost/a.mp4", "file://localhost//a.mp4", "file:///C:/a.mp4?bad",
                    "file:///C:/a.mp4#track", "file:///C:/a%FF.mp4", "file:///C:/%xx.mp4", "file:///C:/a.mp4%"] {
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource.parseFileURL(url) }
        }
        for url in ["rtsp://host/a.mp4", "file:///C:/%43%4F%4E.mp4", "file:///C:/clip%3Ameta.mp4", "file:///C:/clip.lnk"] {
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource(.parse(url)) }
        }
        let local = try WindowsMediaSource(.parse("file://localhost/C:/m%C3%BCsic.MP3"))
        #expect(local.location == "C:\\müsic.MP3")
        #expect(local.container == "mp3")
        let remote = try WindowsMediaSource(.parse("https://example.test/download?id=1"))
        #expect(remote.container.isEmpty)
        #expect(remote.location == "https://example.test/download?id=1")
    }

    @Test func byteSourceCarriesAnExtensionWithoutInvokingSchemeHandlers() throws {
        let bytes = MediaStream.fromBytes([1, 2, 3], mime: "audio/wav", ext: ".WAV")
        let target = try WindowsMediaSource(.stream(bytes))
        #expect(target.container == "wav")
        #expect(target.location.hasPrefix("rune-stream://"))
        for ext in ["", "bad?arg", "a.mp4", "foo/bar", "a\u{0}b"] {
            let unsafe = MediaStream.fromBytes([1], mime: "video/mp4", ext: ext)
            #expect(throws: NativeSurfaceError.self) { try WindowsMediaSource(.stream(unsafe)) }
        }
    }

    #if os(Windows)
    @Test func mediaFoundationProbesAndSeeksTwoIndependentReadersOnOneProvider() throws {
        let data = try Data(contentsOf: mediaFixtureURL("rgbw-variable-rate.mp4"))
        let stream = MediaStream.fromBytes(data, mime: "video/mp4", ext: "MP4")
        let info = try MediaInfo.probe(stream)
        #expect(info.naturalSize != nil)
        let source = try DesktopMediaSource(request: .init(source: .stream(stream)))
        let first = try DesktopMediaDecoder(source: source, kind: .video, headless: true)
        let second = try DesktopMediaDecoder(source: source, kind: .video, headless: true)
        #expect(try first.frame(at: 0.42) != nil)
        #expect(try second.frame(at: 0.1) != nil)
        #expect(try first.frame(at: 0.7) != nil)
        #expect(try second.frame(at: 0.48) != nil)
    }
    #endif
}
#endif
