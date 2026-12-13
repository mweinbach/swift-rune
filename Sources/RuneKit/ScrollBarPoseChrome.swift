import Rune
import RuneMotion

extension KitScrollBarStyle {
    /// Vertical native or ScrollView overlay bars whose layout is completely determined by the
    /// viewport and offset. Custom keys, independent track insets and other
    /// Swift styles remain on the normal observer path.
    internal var isCertifiedVerticalNative: Bool {
        let instantNative = holdDuration == 0 && enterAnim == .instant && leaveAnim == .instant
            && tintSpring == .none
        let scrollViewPill = (showMode == .overlay || showMode == .always) && thumbOnly
            && abs(width - hoverWidth) <= 1e-4 && (areaReveals || holdDuration == 0)
        return !horizontal && key == "scroll-bar" && thumbKey == "thumb"
            && arrows == nil && arrow == 0 && trackStartInset == trackEndInset
            && trackColor == nil && trackHoverColor == nil && trackBorderColor == nil
            && !scrollOnly && (instantNative || scrollViewPill)
    }
}

struct NativeBarChromeDriver: ScrollChromeDriver {
    let slot: ScrollBarLiveSlot
    let style: KitScrollBarStyle
    let overlay: Bool

    func onNormalScroll(_ at: ScrollPos, scrolled: Bool, instant: Bool, now: Double) {
        let watch = ScrollWatchState(active: true, scrolled: scrolled, instant: instant, now: now)
        slot.updateFromScrollPos(at, style: style, watch: watch, resolvedOverlay: overlay)
    }

    func snapshotVerticalNative(now: Double) -> VerticalNativeBarSnapshot? {
        slot.snapshotVerticalNative(overlay: overlay, now: now)
    }

    func postPoseHoldWake(at now: Double) -> Double? {
        overlay ? slot.postPoseHoldWake(at: now) : nil
    }

    func pollExpiredPoseHold(at now: Double) -> Bool {
        overlay && slot.pollExpiredPoseHold(at: now)
    }

    func commitPoseScroll(_ at: ScrollPos, slotLocalRect: SIMD4<Float>, thumbLocalRect: SIMD4<Float>,
                          overlay: Bool, now: Double) {
        func rect(_ r: SIMD4<Float>) -> MotionRect {
            MotionRect.fromXYWH(r.x, r.y, r.z, r.w)
        }
        slot.commitPoseScroll(at, slot: rect(slotLocalRect), thumb: rect(thumbLocalRect), overlay: overlay, now: now)
    }
}
