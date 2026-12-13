# Rune on Android

The Hello app uses the same Swift view and state as the desktop executable. Android loads the Swift shared library through `dev.rune.RuneActivity`, a `NativeActivity` with a virtual accessibility tree and an IME input connection. Rune creates an EGL window surface and draws the production frame with OpenGL ES 3. The minimum Android version for this host is API 24.

Install the matching Swift toolchain and Swift SDK for Android, then configure its NDK sysroot. The verified pair uses Swift 6.4.2 and NDK r30. [Swift SDK for Android setup](https://www.swift.org/documentation/articles/swift-sdk-for-android-getting-started.html)

From the package root, set `ANDROID_HOME` to the Android SDK directory, `ANDROID_NDK_HOME` to the NDK directory, and `RUNE_SWIFT_SDK` to the installed Android `.artifactbundle` directory. Install Android platform 35, SDK Build-Tools 35 or newer and a JDK. Add Android platform-tools for device installs.

## Build and run with the CLI

From the repository root, preview the settings, build a signed APK, or install it on a device.

```sh
swift run rune android build --dry-run
swift run rune android build
swift run rune android run --serial emulator-5554
```

The default Swift build writes `.build/android/RuneHelloAndroid/RuneHelloAndroid-arm64-v8a.apk`. Choose another dynamic SwiftPM product with `-p RuneAndroidHello` or `-p RuneAndroidGallery`. The Java host uses the selected manifest’s `android.app.lib_name` and loads the matching Swift library. The CLI resolves Swift runtime dependencies and packages the GL and font assets. It verifies the APK signature and 16 KiB native-library page alignment before publishing the output.

With no ABI configured, `android run` queries the selected device. Pass `--abi arm64-v8a,x86_64` for one universal APK or add `--split-per-abi` for separate APKs. Swift builds require the requested ABI and minimum API to be present in the installed Swift SDK. Use `--no-launch` to stop after installation or `--inspect-socket localhost:9222` to pass the inspection endpoint to the activity.

### Configure a project

For SwiftPM, pass `--manifest-path /path/to/Package.swift` and the dynamic product name. For Cargo, pass `--manifest-path /path/to/Cargo.toml` and a package with a `cdylib` target. The Cargo build defaults to `x86_64`, reads the pinned Rune dependency’s host sources from `cargo metadata`, and needs `kotlinc` and `kotlin-stdlib.jar`. The Swift Java host only needs Kotlin if you add Kotlin files. Override the host source directory with `--rune-kotlin-dir` and add extra Java or Kotlin paths with repeated `--source` flags.

The CLI reads `[package.metadata.rune.android]` in Cargo.toml, then `[android]` in rune.toml. Environment variables override file settings and command-line flags have the highest priority. Paths in a file are relative to that file. For example, a Swift project can set these defaults in `rune.toml`.

```toml
[android]
package = "Demo"
manifest = "android/AndroidManifest.xml"
abis = ["arm64-v8a", "x86_64"]
min_sdk = 26
compile_sdk = 35
split_per_abi = true
out_dir = "dist/apks"
```

Debug signing reuses a key under the target directory at `android/debug.keystore`. `--release` changes the native build profile. To sign with an existing private key, supply `RUNE_ANDROID_KEYSTORE`, `RUNE_ANDROID_KEY_ALIAS`, `RUNE_ANDROID_STORE_PASS` and optionally `RUNE_ANDROID_KEY_PASS` through the environment. Keep passwords out of project files and shell arguments. Run `swift run rune android --help` for the complete flag list.

## Package a prebuilt Swift library

The existing Python 3 helper also supports packaging a library you built separately.

```sh
swift build --build-system native --swift-sdk swift-6.4.2-RELEASE_android \
  --triple aarch64-unknown-linux-android24 -Xlinker --no-undefined --product RuneHelloAndroid
python3 scripts/package-android-hello.py \
  .build/aarch64-unknown-linux-android24/debug/libRuneHelloAndroid.so \
  --swift-sdk "$RUNE_SWIFT_SDK" --keystore .build/rune-android-debug.jks \
  --out .build/RuneHello.apk
adb install -r .build/RuneHello.apk
adb shell am start -n org.swift.rune.hello/dev.rune.RuneActivity
adb logcat -s SwiftRune
```

The APK includes the arm64 application, its Swift runtime dependencies, Java host classes, fonts, and shared shader sources. The debug keystore at the supplied path lets later builds update the same installation. The first successful swap logs the adapter name and drawable size. Tap the switch to change “Lights off” to “Lights on”.

To embed a different Rune app, export `ANativeActivity_onCreate` from the app's Swift dynamic library as shown in `Sources/Examples/RuneHelloAndroid/Activity.swift`, call `AndroidApp.attach(to:spec:)` or `AndroidApp.attach(to:app:)`, and set the manifest's `android.app.lib_name` to that library's name. The Activity main looper owns the Runtime and GL context through backgrounding, resizes, and surface replacement.

The instrumentation tests activate Rune controls through Android accessibility services and exercise the system input connection with editable and secure fields. [Android host tests](../../Tests/Android/README.md)
