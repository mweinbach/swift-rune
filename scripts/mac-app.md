# Install a Swift Rune app on macOS

Build an executable with SwiftPM, then run `scripts/mac-app` to install it
under `~/Applications`. The following example installs RuneHello and declares
the file formats it can open. Choose formats that your own app handles through
`App.onOpenFiles`.

```sh
xcrun swift build -c release --product rune-hello
scripts/mac-app --name RuneHello --id com.example.runehello --exe rune-hello \
  --bin "$(xcrun swift build -c release --show-bin-path)/rune-hello" \
  --document-type com.example.note:note,.memo:Editor \
  --import-type public.plain-text
```

## Declare the bundle's file types

| Repeatable option | Launch Services declaration |
| --- | --- |
| `--document-type UTI:EXT[,EXT][:ROLE]` | Claims ownership, adds the UTI to `CFBundleDocumentTypes` and exports its extensions through `UTExportedTypeDeclarations`. |
| `--import-type UTI[:ROLE]` | Advertises an existing type in `CFBundleDocumentTypes` with handler rank `Alternate`. |

Use a reverse-DNS UTI such as `com.example.note`. A document declaration needs
at least one extension. Leading dots are optional and repeated extensions are
ignored. Declare each UTI once, regardless of case. The default role is
`Viewer`. Other accepted roles are `Editor`, `Shell`, `QLGenerator` and `None`.

Both declarations set `CFBundleTypeName` and `LSItemContentTypes` from the UTI.
An owned type has rank `Owner` and conforms to `public.data` and
`public.content`. Its declaration uses `public.filename-extension` tags.
Use `--scheme NAME` to pass URL opens to `App.onOpenUrl`. On installation, the
script refreshes Launch Services with `lsregister -f` when available and a
scheme or file type was declared.

## Package and sign

With `--bin`, the installer stages a development app beside its destination.
It copies the executable to `Contents/MacOS/<exe>` and the adjacent SwiftPM
resource bundles for Rune, RuneKit, RuneLight, RuneFX, RuneKitGalleryScene and
the executable to `Contents/Resources`. Rune loads its fonts, cursors, shaders,
math files and gallery resources from the installed bundles first, so the
app can run after you clean the build directory. If your own executable
target has additional resources, resolve its bundle from
`Bundle.main.resourceURL` before falling back to `Bundle.module`.
Use `--icon FILE.icns` for the icon and
`--mic TEXT` for the microphone usage description. The generated plist uses
macOS 14 as its minimum system version and `0.0.1` as the short version.

The installer signs the bundle using `MAC_APP_SIGN` when supplied and falls
back to ad hoc signing if the identity fails. This development build lacks
release entitlements, hardened runtime, signing timestamps and notarization.
For distribution, assemble and sign your own complete release bundle, then
pass `--bundle path/to/App.app` in place of `--bin`. Installation preserves
its symlinks and signature. Declare types before signing. The installer rejects
`--document-type` and `--import-type` with `--bundle`.

## Replace a running app

The installer preserves the running app's arguments when all its instances
agree. Pass new arguments after `--` to override them. Use `--only-relaunch`
to leave a previously closed app closed. With `--wait-idle SECONDS` it waits
while the target is frontmost and the keyboard or mouse was recently active.
A busy marker at `~/Library/Caches/mac-app/busy/<pid>` delays the swap for
up to 15 minutes. The installer asks the running app to quit through Cocoa
and aborts if that fails.

Installers use an exclusive POSIX lock on
`~/Applications/.<name>.app.install.lock` through staging, swap, readiness,
rollback and cleanup. Keep that file in place. A caller delegating to this
installer should let it take the lock. On a first install the staged bundle
moves into place with a rename. Updates use `renamex_np(RENAME_SWAP)`, leaving
the previous bundle in a unique sibling staging directory.

The new process gets a unique `RUNE_READY_DIR`. Rune writes a receipt for its
PID and bundle ID on the first successful frame. The installer waits up to
15 seconds for AppKit and the matching receipt. Older applications that lack
the receipt protocol can use `--no-rune-ready`. Failed readiness restores the
previous bundle and reopens it once the failed replacement exits. If the
replacement refuses to quit, the installer restores the path and leaves the
running process alone. An interrupted update can leave a complete backup in
the staging directory. Preserve that backup for recovery.

Use `--stamp PATH --revision REV` together to record success atomically while
holding the install lock.

## Test locally

The regression suite uses temporary bundles and simulated launches.

```sh
python3 -B scripts/mac_app_install_tests.py
```
