extension Runecap.Identity {
    /// Stable platform identifiers used in v1 captures. Deliberately exclude
    /// the host name, process arguments, environment and any filesystem paths.
    public static func current() -> Self {
        var identity = Self()
        identity.runeVersion = ReadySignal.runeVersion
        #if os(macOS)
        identity.targetOS = "macos"
        #elseif os(iOS)
        identity.targetOS = "ios"
        #elseif os(tvOS)
        identity.targetOS = "tvos"
        #elseif os(visionOS)
        identity.targetOS = "visionos"
        #elseif os(Android)
        identity.targetOS = "android"
        #elseif os(Linux)
        identity.targetOS = "linux"
        #elseif os(Windows)
        identity.targetOS = "windows"
        #elseif os(WASI)
        identity.targetOS = "wasi"
        #else
        identity.targetOS = "unknown"
        #endif
        #if arch(x86_64)
        identity.targetArch = "x86_64"
        #elseif arch(arm64)
        identity.targetArch = "aarch64"
        #elseif arch(arm)
        identity.targetArch = "arm"
        #elseif arch(i386)
        identity.targetArch = "x86"
        #elseif arch(wasm32)
        identity.targetArch = "wasm32"
        #elseif arch(riscv64)
        identity.targetArch = "riscv64"
        #else
        identity.targetArch = "unknown"
        #endif
        return identity
    }
}
