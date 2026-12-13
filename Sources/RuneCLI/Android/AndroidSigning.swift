import Foundation

struct AndroidSigning {
    let keystore: URL
    let debug: Bool
    let alias: String
    private let storePassword, keyPassword: String

    init(_ options: AndroidBuildArgs, target: URL) throws {
        if let path = options.keystore {
            guard let password = options.storePass else {
                throw CLIError("release signing requires a keystore password (pass `--store-pass <pass>` or set `RUNE_ANDROID_STORE_PASS`)")
            }
            guard let name = options.keyAlias else {
                throw CLIError("release signing requires a key alias (pass `--key-alias <alias>` or set `RUNE_ANDROID_KEY_ALIAS`)")
            }
            debug = false
            keystore = URL(fileURLWithPath: path)
            alias = name
            storePassword = password
            keyPassword = options.keyPass ?? password
        } else {
            guard options.storePass == nil, options.keyAlias == nil, options.keyPass == nil else {
                throw CLIError("release signing credential provided without a keystore path (pass `--keystore <file>` or set `RUNE_ANDROID_KEYSTORE`)")
            }
            debug = true
            keystore = target.appendingPathComponent("android/debug.keystore")
            alias = "androiddebugkey"
            storePassword = "android"
            keyPassword = "android"
        }
    }

    var generateDebugKey: [String] {
        ["-genkeypair", "-noprompt", "-keystore", keystore.path, "-storepass", "android", "-keypass", "android",
         "-alias", "androiddebugkey", "-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
         "-dname", "CN=Rune Debug,O=Rune,C=US"]
    }

    func sign(aligned: URL, output: URL) -> (arguments: [String], environment: [String: String]) {
        let store = "RUNE_APKSIGNER_KS_PASS", key = "RUNE_APKSIGNER_KEY_PASS"
        return (["sign", "--ks", keystore.path, "--ks-key-alias", alias, "--ks-pass", "env:\(store)",
                 "--key-pass", "env:\(key)", "--out", output.path, aligned.path],
                [store: storePassword, key: keyPassword])
    }

    static func align(_ apk: AndroidAPK) -> [String] {
        ["-f", "-P", "16", "4", apk.unaligned.path, apk.aligned.path]
    }

    static func alignmentError(_ output: ProjectOutput, version: String) -> CLIError {
        let text = output.diagnostic + "\n" + output.output
        let lower = text.lowercased()
        if lower.contains("unknown option") || lower.contains("invalid option") || lower.contains("unrecognized option") ||
            (lower.contains("zip alignment utility") && !text.contains("-P <pagesize")) {
            return CLIError("Android SDK build-tools \(version) `zipalign` does not support `-P 16` (16 KiB page alignment required for Android 15+ devices). Install Android SDK Build-Tools 35.0.0 or newer.")
        }
        return CLIError("zipalign failed: \(output.failure)")
    }
}
