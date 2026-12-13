import Foundation

// MARK: - iOS multi-MIME clipboard offers (`clipboard/ios.rs` `write_offer`, 7cc1a5736 + cf4c3dd10)

extension Clipboard {
    /// The UIPasteboard write plan for `payload`: a `ClipboardOffer` (`Tx.copyFormats`) is
    /// written as one atomic multi-type item via `IOSPasteboard.prepareOffer` (lazy formats are
    /// resolved here); anything else goes through `IOSPasteboard.prepareWrite`.
    static func iosWritePlan(_ payload: RichClipboardPayload, clearAfter: Double? = nil) -> Result<IOSPasteboardWritePlan, IOSPasteboardError> {
        guard let offer = payload.offer else { return IOSPasteboard.prepareWrite(payload, clearAfter: clearAfter) }
        let formats: [(mime: String, bytes: Data)] = offer.formats.compactMap { mime in
            offer.resolve(mime).map { (mime: mime, bytes: $0) }
        }
        return IOSPasteboard.prepareOffer(formats, secret: payload.isConcealed)
    }
}
