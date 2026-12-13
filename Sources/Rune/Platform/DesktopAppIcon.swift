#if os(Linux) || os(Windows)
import Foundation
#if os(Linux)
import CRuneLinux
#else
import CRuneWin32
#endif

/// Prepare once when the app changes its icon. Window creation consumes the
/// immutable strikes without decoding or resampling on every open.
enum DesktopAppIcon: Sendable, Equatable {
    case pixels(small: Data, big: Data)
    case resource(UInt16)

    static func prepare(_ choice: AppIconChoice) throws -> DesktopAppIcon? {
        switch choice {
        case .bundle: return nil
        case .pair(_, let dark): _ = try decode(dark)
        case .image: break
        }
        guard let bytes = choice.shown(dark: false) else { return nil }
        let (width, height, rgba) = try decode(bytes)
        #if os(Windows)
        let (small, big) = IconResize.pair(rgba, width: width, height: height, small: 32, big: 256)
        return .pixels(small: small, big: big)
        #else
        let big = IconResize.rgba(rgba, width: width, height: height, toWidth: 256, height: 256)
        return .pixels(small: Data(), big: big)
        #endif
    }

    private static func decode(_ bytes: Data) throws -> (Int, Int, Data) {
        do {
            let image = try DecodedImage.decode(data: bytes, id: "rune:app-icon", stillOnly: true)
            guard let (width, height, rgba) = image.toRGBA(),
                  (1...8192).contains(width), (1...8192).contains(height),
                  rgba.count == Int(width) * Int(height) * 4 else {
                throw AppIconError("set_app_icon_choice: unsupported image dimensions")
            }
            return (Int(width), Int(height), Data(rgba))
        } catch let error as AppIconError { throw error }
        catch { throw AppIconError("set_app_icon_choice: \(error)") }
    }

    func install(on window: OpaquePointer) {
        #if os(Windows)
        switch self {
        case let .resource(id):
            rune_win_set_app_icon(window, id, nil, nil)
        case let .pixels(small, big):
            guard small.count == 32 * 32 * 4, big.count == 256 * 256 * 4 else { return }
            small.withUnsafeBytes { s in
                big.withUnsafeBytes { b in
                    rune_win_set_app_icon(window, 0, s.bindMemory(to: UInt8.self).baseAddress,
                                          b.bindMemory(to: UInt8.self).baseAddress)
                }
            }
        }
        #else
        if case let .pixels(_, big) = self, big.count == 256 * 256 * 4 {
            big.withUnsafeBytes { rune_linux_set_app_icon(window, $0.bindMemory(to: UInt8.self).baseAddress) }
        }
        #endif
    }
}
#endif
