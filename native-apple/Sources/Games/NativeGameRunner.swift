import CoreGraphics
import Foundation
import GameController
import libretro_host

enum NativeGameError: LocalizedError {
    case alreadyRunning
    case loadFailed
    case startFailed
    case stopped
    case invalidDownload
    case invalidSave
    case diskControlFailed
    case restartFailed
    case controllerModeFailed

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "A game is already running."
        case .loadFailed: "The emulator couldn’t open this game."
        case .startFailed: "The emulator couldn’t start."
        case .stopped: "The emulator stopped."
        case .invalidDownload: "Moonbase didn’t provide a usable game file."
        case .invalidSave: "Moonfin couldn’t read a usable game save."
        case .diskControlFailed: "The emulator couldn’t change discs."
        case .restartFailed: "The emulator couldn’t restart this game."
        case .controllerModeFailed: "The emulator doesn’t support that controller type."
        }
    }
}

enum NativeGameButton: Int, Sendable {
    case b, y, select, start, up, down, left, right, a, x, l, r, l2, r2

    var mask: UInt16 { 1 << rawValue }
}

struct NativeGameFrame: Sendable {
    let pixels: Data
    let width: Int
    let height: Int
    let stride: Int
    let aspect: Double
    let firstPortReadsAnalog: Bool

    var image: CGImage? {
        guard let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: [.byteOrder32Big, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)],
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

struct NativeGameDiskState: Sendable {
    struct Disc: Identifiable, Sendable {
        let id: Int
        let name: String
    }

    let discs: [Disc]
    let selectedIndex: Int?
    let ejected: Bool
}

actor NativeGameRunner {
    private var session: Session?
    private var touchMask: UInt16 = 0
    private var touchAxes = GameAnalogSticks.zero
    private var paused = false

    static func romExtension(for name: String?) -> String? {
        guard let name else { return nil }
        let suffix = (name as NSString).pathExtension.lowercased()
        let bytes = suffix.utf8
        guard (1...8).contains(bytes.count), bytes.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) }) else { return nil }
        return suffix
    }

    func open(core: URL, rom: URL, directory: URL, gameID: String, systemDirectory: URL? = nil,
              options: [String: String] = [:], initialState: Data? = nil, audio: Bool = true,
              controllerBindings: [GameControllerKey: GameControllerBindings] = [:]) throws {
        guard session == nil else { throw NativeGameError.alreadyRunning }
        try Task.checkCancellation()
        let system = systemDirectory ?? directory.appending(path: "system", directoryHint: .isDirectory)
        let saves = directory.appending(path: "saves", directoryHint: .isDirectory)
        for folder in [system, saves] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let signals = Signals()
        var callbacks = lh_callbacks()
        callbacks.user = Unmanaged.passUnretained(signals).toOpaque()
        callbacks.frame_ready = { Signals.from($0)?.markFrame() }
        callbacks.geometry_changed = { user, _, _, aspect in Signals.from(user)?.setAspect(aspect) }
        callbacks.core_shutdown = { Signals.from($0)?.stop() }
        callbacks.fatal_error = { user, _ in Signals.from(user)?.stop() }
        callbacks.controller_count = { _ in Int32(GCController.controllers().filter { $0.extendedGamepad != nil }.count) }
        guard let host = lh_create(LH_FORMAT_RGBA8888, callbacks) else { throw NativeGameError.loadFailed }
        let active = Session(host: host, signals: signals)
        active.input.setControllerBindings(controllerBindings)
        var geometry = lh_av_info()
        let savedOptions = options.sorted { $0.key < $1.key }
        let keys = savedOptions.map { strdup($0.key) }
        let values = savedOptions.map { strdup($0.value) }
        defer {
            keys.forEach { free($0) }
            values.forEach { free($0) }
        }
        guard keys.allSatisfy({ $0 != nil }), values.allSatisfy({ $0 != nil }) else { throw NativeGameError.loadFailed }
        let keyPointers = keys.map { $0.map { UnsafePointer($0) } }
        let valuePointers = values.map { $0.map { UnsafePointer($0) } }
        let loaded = lh_load(host, core.path, rom.path, system.path, saves.path, gameID, keyPointers, valuePointers,
            Int32(savedOptions.count), &geometry)
        guard loaded != LH_ERR_SESSION_BUSY.rawValue else { throw NativeGameError.alreadyRunning }
        guard loaded == LH_OK.rawValue else { throw NativeGameError.loadFailed }
        try Task.checkCancellation()
        signals.setAspect(geometry.aspect)
        if let initialState { try restoreState(initialState, on: host) }
        try Task.checkCancellation()
        guard lh_start(host) == 0 else { throw NativeGameError.startFailed }
        active.start(audio: audio, sampleRate: geometry.sample_rate)
        session = active
    }

    func frame() throws -> NativeGameFrame? {
        guard let session, let aspect = try session.signals.takeFrame() else { return nil }
        var pointer: UnsafeRawPointer?
        var width: Int32 = 0
        var height: Int32 = 0
        var stride: Int32 = 0
        guard lh_get_frame(session.host, &pointer, &width, &height, &stride) == 1,
              let pointer, width > 0, height > 0, stride >= width * 4 else { return nil }
        let ports = lh_analog_stick_ports(session.host)
        session.input.setNativeAnalogPorts(ports)
        let pixels = Data(bytes: pointer, count: Int(stride) * Int(height))
        return NativeGameFrame(pixels: pixels, width: Int(width), height: Int(height), stride: Int(stride),
            aspect: aspect > 0 ? aspect : Double(width) / Double(height), firstPortReadsAnalog: ports & 1 != 0)
    }

    func setInput(_ button: NativeGameButton, pressed: Bool) throws {
        guard session != nil else { throw NativeGameError.stopped }
        setTouchInputs(pressed ? touchMask | button.mask : touchMask & ~button.mask)
    }

    func setTouchInputs(_ mask: UInt16, sticks: GameAnalogSticks = .zero) {
        guard let session, touchMask != mask || touchAxes != sticks,
              !paused || (mask == 0 && sticks == .zero) else { return }
        touchMask = mask
        touchAxes = sticks
        session.input.setNativePadState(mask: mask, sticks: sticks)
    }

    func availableTouchControllerModes(for core: String?) -> [NativeTouchControllerMode] {
        guard let session else { return [.standard] }
        var identifiers: [UInt32] = []
        for index in 0..<lh_controller_type_count(session.host, 0) {
            var controller = lh_controller_type()
            guard lh_get_controller_type(session.host, 0, index, &controller) == 0 else { break }
            identifiers.append(controller.id)
        }
        return NativeTouchControllerMode.available(core: core, controllerIDs: identifiers)
    }

    func setTouchControllerMode(_ mode: NativeTouchControllerMode) throws {
        guard let session else { throw NativeGameError.stopped }
        setTouchInputs(0)
        session.input.clearNativeAnalogAxes()
        session.input.setNativeAnalogPorts(0)
        guard lh_set_controller_type(session.host, 0, mode.rawValue) == 0 else {
            throw NativeGameError.controllerModeFailed
        }
    }

    func pulseTouchStick(_ side: GameAnalogSide, axes: GameAnalogAxes) async {
        guard let sessionID = session?.id, !paused, touchAxes[side] == .zero else { return }
        var motion = touchAxes
        motion[side] = axes
        setTouchInputs(touchMask, sticks: motion)
        try? await Task.sleep(for: .milliseconds(150))
        guard session?.id == sessionID, touchAxes[side] == axes else { return }
        motion = touchAxes
        motion[side] = .zero
        setTouchInputs(touchMask, sticks: motion)
    }

    func pulseTouchInput(_ button: NativeGameButton) {
        guard !paused else { return }
        pulseInput(button)
    }

    func setPaused(_ paused: Bool) {
        guard let session else { return }
        self.paused = paused
        session.input.setNativeMenuOpen(paused)
        if paused {
            setTouchInputs(0)
            lh_pause(session.host)
        } else {
            lh_resume(session.host)
        }
        session.audio?.setPaused(paused)
    }

    func takeControllerMenuRequest() -> Bool {
        session?.signals.takeControllerMenuRequest() ?? false
    }

    func controllerDevices() -> [GameControllerDevice] {
        session?.input.controllerDevices ?? []
    }

    func applyControllerBindings(_ bindings: [GameControllerKey: GameControllerBindings]) {
        guard !Task.isCancelled else { return }
        session?.input.setControllerBindings(bindings)
    }

    func pulseInput(_ button: NativeGameButton) {
        session?.input.pulse(index: button.rawValue, durationMs: 150)
    }

    func saveState() throws -> Data {
        guard let host = session?.host else { throw NativeGameError.stopped }
        let size = lh_serialize_size(host)
        guard (1...MoonbaseGameSaveRemote.maximumBytes).contains(size) else { throw NativeGameError.invalidSave }
        var bytes = Data(count: size)
        let result = bytes.withUnsafeMutableBytes { lh_serialize(host, $0.baseAddress, size) }
        guard result == 0 else { throw NativeGameError.invalidSave }
        return bytes
    }

    func restoreState(_ bytes: Data) throws {
        guard let host = session?.host else { throw NativeGameError.stopped }
        try restoreState(bytes, on: host)
    }

    private func restoreState(_ bytes: Data, on host: OpaquePointer) throws {
        guard (1...MoonbaseGameSaveRemote.maximumBytes).contains(bytes.count) else { throw NativeGameError.invalidSave }
        let result = bytes.withUnsafeBytes { lh_unserialize(host, $0.baseAddress, $0.count) }
        guard result == 0 else { throw NativeGameError.invalidSave }
    }

    func coreOptions() -> [NativeGameCoreOption] {
        guard let host = session?.host else { return [] }
        var options: [NativeGameCoreOption] = []
        for index in 0..<lh_option_count(host) {
            var option = lh_option()
            guard lh_get_option(host, index, &option) == 0 else { break }
            let id = withUnsafeBytes(of: &option.id, decodeOptionString)
            let label = withUnsafeBytes(of: &option.label, decodeOptionString)
            let current = withUnsafeBytes(of: &option.current, decodeOptionString)
            let count = min(Int(option.choice_count), Int(LH_OPTION_CHOICE_MAX))
            let width = Int(LH_OPTION_VALUE_MAX)
            let choices = withUnsafeBytes(of: &option.choices) { bytes in
                (0..<count).map { index in
                    let start = index * width
                    return decodeOptionString(UnsafeRawBufferPointer(rebasing: bytes[start..<(start + width)]))
                }
            }
            if !id.isEmpty, !choices.isEmpty {
                options.append(NativeGameCoreOption(id: id, label: label.isEmpty ? id : label, current: current, choices: choices))
            }
        }
        return options
    }

    func setCoreOption(id: String, value: String) throws -> [NativeGameCoreOption] {
        guard let host = session?.host else { throw NativeGameError.stopped }
        guard coreOptions().contains(where: { $0.id == id && $0.choices.contains(value) }) else {
            throw NativeGameCoreSettingsError.invalidOption
        }
        lh_set_option(host, id, value)
        let options = coreOptions()
        guard options.contains(where: { $0.id == id && $0.current == value }) else {
            throw NativeGameCoreSettingsError.invalidOption
        }
        return options
    }

    func restart(resetOptions: Bool = false) throws -> [NativeGameCoreOption] {
        guard let session else { throw NativeGameError.stopped }
        let wasPaused = paused
        setPaused(true)
        if resetOptions {
            for option in coreOptions() {
                if let value = option.choices.first, value != option.current {
                    lh_set_option(session.host, option.id, value)
                }
            }
        }
        var geometry = lh_av_info()
        guard lh_restart_with_info(session.host, &geometry) == 0 else { throw NativeGameError.restartFailed }
        session.signals.setAspect(geometry.aspect)
        session.updateAudioRate(geometry.sample_rate)
        setPaused(wasPaused)
        return coreOptions()
    }

    private func decodeOptionString(_ bytes: UnsafeRawBufferPointer) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    func diskState() -> NativeGameDiskState? {
        guard let host = session?.host else { return nil }
        var state = lh_disk_state()
        guard lh_get_disk_state(host, &state) == 0 else { return nil }
        let indices = 0..<min(Int(state.image_count), 64)
        let discs = indices.map { index in
            var bytes = [CChar](repeating: 0, count: 128)
            let label = bytes.withUnsafeMutableBufferPointer { buffer -> String? in
                guard let address = buffer.baseAddress,
                      lh_get_disk_label(host, UInt32(index), address, buffer.count) == 0 else { return nil }
                let text = String(cString: address).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            return NativeGameDiskState.Disc(id: index, name: label ?? "Disc \(index + 1)")
        }
        let index = Int(state.image_index)
        return NativeGameDiskState(discs: discs, selectedIndex: indices.contains(index) ? index : nil, ejected: state.ejected != 0)
    }

    func ejectDisk() throws {
        guard let host = session?.host else { throw NativeGameError.stopped }
        guard lh_set_disk_ejected(host, 1) == 0 else { throw NativeGameError.diskControlFailed }
    }

    func insertDisk(_ index: Int) throws {
        guard let host = session?.host else { throw NativeGameError.stopped }
        guard let index = UInt32(exactly: index), lh_insert_disk(host, index) == 0 else { throw NativeGameError.diskControlFailed }
    }

    func close() {
        session = nil
        touchMask = 0
        touchAxes = .zero
        paused = false
    }

    private final class Session {
        let id = UUID()
        let host: OpaquePointer
        let signals: Signals
        #if os(tvOS)
        let input = GameInputController(startPolicy: .television)
        #else
        let input = GameInputController(startPolicy: .nativeTouch)
        #endif
        private(set) var audio: GameAudioOutput?
        private var sampleRate: Double = 0
        private var controlsStarted = false

        init(host: OpaquePointer, signals: Signals) {
            self.host = host
            self.signals = signals
        }

        func start(audio: Bool, sampleRate: Double) {
            input.attach(host: host)
            input.onMenuPressed = { [signals] in signals.requestControllerMenu() }
            input.start()
            controlsStarted = true
            if audio {
                let output = GameAudioOutput(host: host)
                self.audio = output
                self.sampleRate = sampleRate
                _ = output.start(sampleRate: sampleRate)
            }
        }

        func updateAudioRate(_ sampleRate: Double) {
            guard let audio, self.sampleRate != sampleRate else { return }
            audio.stop()
            self.sampleRate = sampleRate
            _ = audio.start(sampleRate: sampleRate)
        }

        deinit {
            if controlsStarted { input.stop() }
            audio?.stop()
            lh_destroy(host)
        }
    }

    private final class Signals {
        private let lock = NSLock()
        private var pending = false
        private var aspect: Double = 0
        private var stopped = false
        private var controllerMenuRequested = false

        static func from(_ pointer: UnsafeMutableRawPointer?) -> Signals? {
            pointer.map { Unmanaged<Signals>.fromOpaque($0).takeUnretainedValue() }
        }

        func markFrame() { lock.withLock { pending = true } }
        func setAspect(_ aspect: Double) { lock.withLock { self.aspect = aspect.isFinite ? aspect : 0 } }
        func stop() { lock.withLock { stopped = true } }
        func requestControllerMenu() { lock.withLock { controllerMenuRequested = true } }

        func takeControllerMenuRequest() -> Bool {
            lock.withLock {
                defer { controllerMenuRequested = false }
                return controllerMenuRequested
            }
        }

        func takeFrame() throws -> Double? {
            try lock.withLock {
                guard !stopped else { throw NativeGameError.stopped }
                guard pending else { return nil }
                pending = false
                return aspect
            }
        }
    }
}
