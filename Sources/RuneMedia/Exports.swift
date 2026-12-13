// Keep type identity across the standalone import and existing Rune clients.
@_exported import Rune

/// Stable identifier of an audio mixer track. The Rune umbrella module
/// spells this AudioTrackID to keep RuneMotion.TrackId unambiguous.
public typealias TrackId = Rune.AudioTrackID
