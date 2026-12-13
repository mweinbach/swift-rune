#if os(Linux)
import Foundation
import Glibc
import Dispatch

/// A dispatcher connection is private to the queue. Application callbacks run
/// on a separate serial queue and may synchronously query the current voices.
final class LinuxSpeech: SpeechBackend, @unchecked Sendable {
    private let sink: SpeechSink
    private let io = DispatchQueue(label: "rune.speech.ssip")
    private let events = DispatchQueue(label: "rune.speech.ssip.events")
    private let endpoint: SSIP.Endpoint?
    private var triedSpawn = false
    private var dispatcher: SpeechDispatcher?
    private var reader: DispatchSourceRead?
    private var voiceList: [SpeechVoice] = []
    private var defaultVoice: SpeechVoice?
    private var overridden = false

    init(_ sink: SpeechSink, endpoint: SSIP.Endpoint? = nil) {
        self.sink = sink
        self.endpoint = endpoint
    }

    var available: Bool { io.sync { (try? connect()) != nil } }

    var voices: [SpeechVoice] {
        io.sync {
            _ = try? connect()
            return voiceList
        }
    }

    func refreshVoices() {
        io.async { [self] in
            do {
                let list = try connect().request("LIST SYNTHESIS_VOICES")
                guard list.ok else { return }
                voiceList = SSIP.voices(list.lines)
                emit(.voicesChanged)
            } catch { disconnect() }
        }
    }

    func start(_ request: SpeechRequest) throws(SpeechError) {
        io.async { [self] in
            do {
                let transport = try connect()
                try configure(transport, request.options)
                let begin = try transport.request("SPEAK")
                guard begin.ok else {
                    emit(.failed(id: request.id, error: .backend("SSIP SPEAK rejected: \(begin.message)")))
                    return
                }
                let reply = try transport.request(SSIP.dotStuff(SSIP.ssml(request.text)), assigning: request.id)
                guard reply.code == 225 && reply.id != nil else {
                    emit(.failed(id: request.id, error: .backend("SSIP SPEAK failed: \(reply.message)")))
                    return
                }
            } catch {
                disconnect()
                emit(.failed(id: request.id, error: error as? SpeechError ?? .backend(String(describing: error))))
            }
        }
    }

    func pause() { send("PAUSE SELF") }
    func resume() { send("RESUME SELF") }
    func stop() { send("CANCEL SELF") }

    func shutdown() {
        io.async { [self] in
            guard let dispatcher else { return }
            _ = try? dispatcher.request("CANCEL SELF")
            _ = try? dispatcher.request("QUIT")
            disconnect(fail: false)
        }
    }

    private func send(_ command: String) {
        io.async { [self] in
            do { _ = try dispatcher?.request(command) } catch { disconnect() }
        }
    }

    private func emit(_ event: SpeechEvent) {
        events.async { [sink] in sink.emit(event) }
    }

    private func configure(_ link: SpeechDispatcher, _ options: SpeechOptions) throws {
        try link.request("SET SELF RATE \(SSIP.rate(options.rateValue))")
        try link.request("SET SELF PITCH \(SSIP.pitch(options.pitchValue))")
        try link.request("SET SELF VOLUME \(SSIP.volume(options.volumeValue))")
        if let arg = options.voiceID ?? options.languageTag {
            let value = SSIP.clean(arg)
            if !value.isEmpty {
                let key = options.voiceID == nil ? "LANGUAGE" : "SYNTHESIS_VOICE"
                try link.request("SET SELF \(key) \(value)")
                overridden = true
            }
        } else if overridden {
            if let name = defaultVoice {
                let language = SSIP.clean(name.language)
                if !language.isEmpty { try link.request("SET SELF LANGUAGE \(language)") }
                try link.request("SET SELF SYNTHESIS_VOICE \(SSIP.clean(name.id))")
            } else {
                try link.request("SET SELF VOICE MALE1")
            }
            overridden = false
        }
    }

    private func connect() throws -> SpeechDispatcher {
        if let dispatcher { return dispatcher }
        guard let address = endpoint ?? SSIP.Endpoint.resolve(ProcessInfo.processInfo.environment) else {
            throw SpeechError.unavailable("no speech-dispatcher socket path found")
        }
        var handle = SpeechDispatcher.open(address)
        if handle == nil, endpoint == nil, case .unix = address, !triedSpawn {
            triedSpawn = true
            trySpawn()
            handle = SpeechDispatcher.open(address)
        }
        guard let fd = handle else { throw SpeechError.unavailable("speech-dispatcher is not running or installed") }
        let link = SpeechDispatcher(fd: fd) { [weak self] in self?.emit($0) }
        do {
            let client = try link.request("SET SELF CLIENT_NAME rune:speech:main")
            guard client.ok else {
                throw SpeechError.unavailable("SSIP CLIENT_NAME failed: \(client.message)")
            }
            let notification = try link.request("SET SELF NOTIFICATION ALL ON")
            guard notification.ok else {
                throw SpeechError.unavailable("SSIP NOTIFICATION ALL ON rejected: \(notification.message)")
            }
            try link.request("SET SELF SSML_MODE ON")
            let list = try link.request("LIST SYNTHESIS_VOICES")
            voiceList = list.ok ? SSIP.voices(list.lines) : []
            defaultVoice = voiceList.first
            overridden = false
        } catch {
            close(fd)
            throw error
        }
        dispatcher = link
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: io)
        source.setEventHandler { [weak self] in
            guard let self, let dispatcher = self.dispatcher, dispatcher.fd == fd else { return }
            do { try dispatcher.read() } catch { self.disconnect() }
        }
        source.setCancelHandler { close(fd) }
        reader = source
        source.resume()
        return link
    }

    private func disconnect(fail: Bool = true) {
        let active = dispatcher?.active
        dispatcher = nil
        reader?.cancel()
        reader = nil
        if fail, let active {
            emit(.failed(id: active.id, error: .unavailable("speech-dispatcher connection closed unexpectedly")))
        }
    }

    private func trySpawn() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["speech-dispatcher", "--spawn"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exit = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exit.signal() }
        do {
            try process.run()
            _ = exit.wait(timeout: .now() + .milliseconds(500))
        } catch {}
    }
}
#endif
