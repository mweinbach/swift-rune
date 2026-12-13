#if os(Windows)
import CRuneWin32
import Foundation
import RuneRef

struct Win32Cursor {
    private let images = CursorImageCache<CursorRaster>()

    mutating func apply(_ cursor: Cursor, dpi: UInt32, window: OpaquePointer) {
        let picture: CursorImage?
        if case .image(let image) = cursor { picture = image }
        else { picture = Cursor.bundledImage(for: cursor) }
        if let picture, let raster = images.raster(picture, at: Win32DpiScale.scaleFactor(forDPI: dpi)) {
            let w = Int32(raster.width), h = Int32(raster.height)
            let set = raster.rgba.withUnsafeBufferPointer {
                rune_win_cursor_image(window, $0.baseAddress, w, h, w, h,
                    Int32(raster.hot.x), Int32(raster.hot.y), 1)
            }
            if set != 0 { return }
        }
        let native: RuneWinCursor
        switch cursor {
        case .default, .alias, .copy, .image: native = RUNE_CURSOR_ARROW
        case .text: native = RUNE_CURSOR_TEXT
        case .pointer, .grab: native = RUNE_CURSOR_HAND
        case .move, .grabbing, .allScroll: native = RUNE_CURSOR_MOVE
        case .notAllowed: native = RUNE_CURSOR_DENIED
        case .resizeColumn, .resizeEw, .resizeE, .resizeW: native = RUNE_CURSOR_COLUMN
        case .resizeRow, .resizeNs, .resizeN, .resizeS: native = RUNE_CURSOR_ROW
        case .crosshair, .cell, .zoomIn, .zoomOut: native = RUNE_CURSOR_CROSS
        case .resizeNwse: native = RUNE_CURSOR_NWSE
        case .resizeNesw: native = RUNE_CURSOR_NESW
        case .progress: native = RUNE_CURSOR_PROGRESS
        case .wait: native = RUNE_CURSOR_WAIT
        case .help: native = RUNE_CURSOR_HELP
        case .hidden: native = RUNE_CURSOR_HIDDEN
        }
        rune_win_cursor(window, native)
    }
}
#endif
