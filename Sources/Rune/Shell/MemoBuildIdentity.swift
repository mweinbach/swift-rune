/// Identity used by cached subtrees in this build. Swift's digest scope
/// already folds both the memo path and the optional virtual list/row pair
/// into its parent lane. Verification builds must not write stream history.
package func memoBuildScope() -> UInt64? {
    guard let scope = MemoScope.current, !scope.isVerificationDryRun else { return nil }
    return MemoDigestScope(.single(0), in: scope).parent
}

/// A render pass advances once per build, across all virtual rows. The
/// scope is stable across passes and includes the memo and virtual row keys.
package func memoBuildScopePass() -> (pass: UInt64, scope: UInt64)? {
    guard let current = MemoScope.current, let scope = memoBuildScope() else { return nil }
    return (current.pass, scope)
}
