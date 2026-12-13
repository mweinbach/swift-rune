// The same virtual paths are used for live development and packaged builds.
import CPanelScripts
import RunePsychoScript

func bundledModules(_ group: String) -> Sources {
    var count = 0
    let modules = rune_panel_modules(&count)
    var sources = Sources()
    for item in UnsafeBufferPointer(start: modules, count: count) where String(cString: item.group) == group {
        let path = String(cString: item.path)
        let bytes = UnsafeBufferPointer(start: item.bytes, count: item.size)
        #if RunePsychoScriptRuntimeOnly
        sources.insertPSBC(path, Array(bytes))
        #else
        sources.insert(path, String(decoding: bytes, as: UTF8.self))
        #endif
    }
    return sources
}
