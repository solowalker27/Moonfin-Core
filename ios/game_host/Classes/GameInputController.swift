import Foundation
import GameController
import libretro_host

enum GameAnalogSide: Hashable, Sendable { case left, right }

struct GameAnalogAxes: Equatable, Sendable {
  let x: Int16
  let y: Int16

  static let zero = Self(x: 0, y: 0)

  init(x: Int16, y: Int16) {
    self.x = x
    self.y = y
  }

  init(normalizedX: Double, normalizedY: Double) {
    self.init(x: Self.signedAxis(normalizedX), y: Self.signedAxis(normalizedY))
  }

  private static func signedAxis(_ value: Double) -> Int16 {
    guard value.isFinite else { return 0 }
    return Int16((max(-1, min(1, value)) * 32767).rounded())
  }
}

struct GameAnalogSticks: Equatable, Sendable {
  var left: GameAnalogAxes
  var right: GameAnalogAxes

  static let zero = Self(left: .zero, right: .zero)

  subscript(side: GameAnalogSide) -> GameAnalogAxes {
    get { side == .left ? left : right }
    set {
      switch side {
      case .left: left = newValue
      case .right: right = newValue
      }
    }
  }

  func overlay(_ touch: Self) -> Self {
    Self(left: touch.left == .zero ? left : touch.left, right: touch.right == .zero ? right : touch.right)
  }
}

// Maps connected controllers to per-port RetroPad bitmasks and reports every
// change to the host's input latch (lh_set_input) as it happens, so a press
// shorter than one core frame still lands. Button changes on port 0 also
// mirror to Flutter so the in-game overlay can be driven with the same
// controller, and the Menu button opens it.
final class GameInputController {
  enum StartPolicy: Equatable {
    case flutter
    case nativeTouch
    case television
  }

  private enum Pad {
    static let b: UInt16 = 1 << 0
    static let y: UInt16 = 1 << 1
    static let select: UInt16 = 1 << 2
    static let start: UInt16 = 1 << 3
    static let up: UInt16 = 1 << 4
    static let down: UInt16 = 1 << 5
    static let left: UInt16 = 1 << 6
    static let right: UInt16 = 1 << 7
    static let a: UInt16 = 1 << 8
    static let x: UInt16 = 1 << 9
    static let l: UInt16 = 1 << 10
    static let r: UInt16 = 1 << 11
    static let l2: UInt16 = 1 << 12
    static let r2: UInt16 = 1 << 13
    static let l3: UInt16 = 1 << 14
    static let r3: UInt16 = 1 << 15
  }

  // Masks are written on the main thread and read from the host run loop, so
  // every access goes through the lock.
  private let maskLock = NSLock()
  private let startPolicy: StartPolicy
  private var portMasks = [UInt16](repeating: 0, count: 4)
  private var physicalMasks = [UInt16](repeating: 0, count: 4)
  private var physicalStickDirections = [UInt16](repeating: 0, count: 4)
  private var physicalSticks = [GameAnalogSticks](repeating: .zero, count: 4)
  private var touchSticks = GameAnalogSticks.zero
  private var nativeAnalogPorts: UInt32 = 0
  private var devices = [ObjectIdentifier?](repeating: nil, count: 4)
  private var deviceProfiles = [GameControllerDevice?](repeating: nil, count: 4)
  private var bindings: [GameControllerKey: GameControllerBindings] = [:]
  private var pulseMask: UInt16 = 0
  private var pulseWork: [Int: (token: UUID, work: DispatchWorkItem)] = [:]
  private var startHold: DispatchWorkItem?
  private var startGeneration = 0
  private var nativeMenuOpen = false
  private var televisionMenuPressed = false

  // RetroPad mask supplied from Dart (keyboard play and the deferred Start).
  private var dartMask: UInt16 = 0

  // Set by attach(host:) once GameSession has created the C host, cleared by
  // stop(). Every mutation below reports its combined mask to the host's
  // input latch immediately, rather than the host reading an instantaneous
  // level whenever the core happens to poll - the level-sampling approach
  // dropped presses shorter than one core frame. See lh_set_input's comment
  // in libretro_host.h.
  private var host: OpaquePointer?

  var onButton: ((Int, Bool) -> Void)?
  var onMenuPressed: (() -> Void)?
  var onControllersChanged: ((Int) -> Void)?

  private var observers: [NSObjectProtocol] = []

  init(startPolicy: StartPolicy = .flutter) {
    self.startPolicy = startPolicy
  }

  var controllerCount: Int {
    GCController.controllers().filter { $0.extendedGamepad != nil }.count
  }

  var controllerDevices: [GameControllerDevice] {
    maskLock.withLock { deviceProfiles.compactMap { $0 } }
  }

  func setControllerBindings(_ bindings: [GameControllerKey: GameControllerBindings]) {
    maskLock.withLock {
      self.bindings = bindings
      for port in portMasks.indices where deviceProfiles[port] != nil {
        updateMappedPortLocked(port)
      }
    }
  }

  func setNativeAnalogPorts(_ ports: UInt32) {
    maskLock.withLock {
      guard startPolicy != .flutter, nativeAnalogPorts != ports else { return }
      let changedPorts = nativeAnalogPorts ^ ports
      nativeAnalogPorts = ports
      if changedPorts & 1 != 0 { touchSticks = .zero }
      for port in portMasks.indices where changedPorts & (1 << port) != 0 {
        updateMappedPortLocked(port)
      }
    }
  }

  func clearNativeAnalogAxes() {
    maskLock.withLock {
      touchSticks = .zero
      physicalSticks = [GameAnalogSticks](repeating: .zero, count: portMasks.count)
      pushAllLocked()
    }
  }

  func setNativePadState(mask: UInt16, sticks: GameAnalogSticks) {
    maskLock.withLock {
      dartMask = mask
      touchSticks = isAnalogLocked(0) ? sticks : .zero
      pushLocked(0)
    }
  }

  private func updateMappedPortLocked(_ port: Int) {
    let systemButtons = portMasks[port] & (Pad.start | Pad.select)
    portMasks[port] = mappedPhysicalInputLocked(port) | systemButtons
    pushLocked(port)
  }

  private func isAnalogLocked(_ port: Int) -> Bool {
    startPolicy != .flutter && nativeAnalogPorts & (1 << port) != 0
  }

  private func mappedPhysicalInputLocked(_ port: Int) -> UInt16 {
    let stickDirections = isAnalogLocked(port) ? 0 : physicalStickDirections[port]
    return remapLocked(physicalMasks[port] | stickDirections, port: port)
  }

  func start() {
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: .GCControllerDidConnect, object: nil, queue: .main
      ) { [weak self] _ in
        self?.attachAll()
        self?.onControllersChanged?(self?.controllerCount ?? 0)
      })
    observers.append(
      center.addObserver(
        forName: .GCControllerDidDisconnect, object: nil, queue: .main
      ) { [weak self] _ in
        self?.attachAll()
        self?.onControllersChanged?(self?.controllerCount ?? 0)
      })
    attachAll()
    GCController.startWirelessControllerDiscovery()
  }

  func stop() {
    GCController.stopWirelessControllerDiscovery()
    observers.forEach { NotificationCenter.default.removeObserver($0) }
    observers.removeAll()
    for controller in GCController.controllers() {
      controller.extendedGamepad?.valueChangedHandler = nil
      controller.extendedGamepad?.buttonMenu.pressedChangedHandler = nil
      controller.extendedGamepad?.buttonOptions?.pressedChangedHandler = nil
    }
    maskLock.lock()
    pulseWork.values.forEach { $0.work.cancel() }
    pulseWork.removeAll()
    cancelStartHoldLocked()
    nativeMenuOpen = false
    televisionMenuPressed = false
    devices = [nil, nil, nil, nil]
    deviceProfiles = [nil, nil, nil, nil]
    pulseMask = 0
    dartMask = 0
    portMasks = [0, 0, 0, 0]
    physicalMasks = [0, 0, 0, 0]
    physicalStickDirections = [0, 0, 0, 0]
    physicalSticks = [GameAnalogSticks](repeating: .zero, count: portMasks.count)
    touchSticks = .zero
    nativeAnalogPorts = 0
    pushAllLocked()
    host = nil
    maskLock.unlock()
  }

  // Called once, right after GameSession creates the C host and before
  // input.start() can produce any events, so every push below always has
  // somewhere to land.
  func attach(host: OpaquePointer?) {
    maskLock.lock()
    self.host = host
    maskLock.unlock()
  }

  func mask(forPort port: Int) -> UInt16 {
    maskLock.lock()
    defer { maskLock.unlock() }
    return maskLocked(forPort: port)
  }

  private func maskLocked(forPort port: Int) -> UInt16 {
    guard port >= 0, port < portMasks.count else { return 0 }
    guard port == 0 else { return portMasks[port] }
    // On iPhone a short primary Menu press reaches the core as a pulse.
    // On Apple TV Options is a normal Start input and Menu is separately routed.
    let physical = startPolicy == .television ? portMasks[0] : portMasks[0] & ~Pad.start
    return physical | pulseMask | dartMask
  }

  // Reports port's combined mask to the host's input latch. Must be called
  // with maskLock already held, so the read of portMasks/pulseMask/dartMask
  // and the read of host that produce the pushed value are from one
  // consistent snapshot.
  private func pushLocked(_ port: Int) {
    guard let host, port >= 0, port < portMasks.count else { return }
    let mask = maskLocked(forPort: port)
    if startPolicy == .flutter {
      lh_set_input(host, Int32(port), mask)
    } else {
      let hardware = isAnalogLocked(port) ? physicalSticks[port] : .zero
      let sticks = port == 0 ? hardware.overlay(touchSticks) : hardware
      lh_set_pad_state(host, Int32(port), mask, sticks.left.x, sticks.left.y, sticks.right.x, sticks.right.y, 0, 0)
    }
  }

  private func pushAllLocked() {
    for port in 0..<portMasks.count { pushLocked(port) }
  }

  func setDartMask(_ mask: UInt16) {
    maskLock.lock()
    dartMask = mask
    pushLocked(0)
    maskLock.unlock()
  }

  // Flutter sends its virtual axes separately from its digital button state.
  func setDartPadState(
    lx: Int16, ly: Int16, rx: Int16, ry: Int16, l2: UInt16, r2: UInt16
  ) {
    maskLock.lock()
    if let host {
      lh_set_pad_state(host, 0, maskLocked(forPort: 0), lx, ly, rx, ry, l2, r2)
    }
    maskLock.unlock()
  }

  func setPointer(pressed: Bool, x: Int16, y: Int16) {
    maskLock.lock()
    if let host { lh_set_pointer(host, 0, pressed ? 1 : 0, x, y) }
    maskLock.unlock()
  }

  func pulse(index: Int, durationMs: Int) {
    guard index >= 0, index < 16 else { return }
    maskLock.withLock { pulseLocked(index: index, durationMs: durationMs) }
  }

  private func pulseLocked(index: Int, durationMs: Int) {
    let bit = UInt16(1) << UInt16(index)
    pulseMask |= bit
    pushLocked(0)
    pulseWork[index]?.work.cancel()
    let token = UUID()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.maskLock.withLock {
        guard self.pulseWork[index]?.token == token else { return }
        self.pulseWork[index] = nil
        self.pulseMask &= ~bit
        self.pushLocked(0)
      }
    }
    pulseWork[index] = (token, work)
    DispatchQueue.main.asyncAfter(
      deadline: .now() + Double(durationMs) / 1000.0, execute: work)
  }

  private func attachAll() {
    let pads = GCController.controllers().filter { $0.extendedGamepad != nil }
    updateControllerRoster(pads.map {
      (ObjectIdentifier($0), GameControllerModel(category: $0.productCategory, vendor: $0.vendorName ?? ""))
    })
    for (port, controller) in pads.enumerated() where port < portMasks.count {
      controller.playerIndex = GCControllerPlayerIndex(rawValue: port) ?? .indexUnset
      let gamepad = controller.extendedGamepad!
      let identifier = ObjectIdentifier(controller)
      gamepad.valueChangedHandler = { [weak self] pad, _ in
        self?.refresh(pad: pad, port: port, controllerID: identifier)
      }
      // buttonMenu changes do not always reach valueChangedHandler, so refresh
      // from its own handler too.
      gamepad.buttonMenu.pressedChangedHandler = { [weak self, weak gamepad] _, _, _ in
        guard let gamepad else { return }
        self?.refresh(pad: gamepad, port: port, controllerID: identifier)
      }
      gamepad.buttonOptions?.pressedChangedHandler = { [weak self, weak gamepad] _, _, _ in
        guard let gamepad else { return }
        self?.refresh(pad: gamepad, port: port, controllerID: identifier)
      }
    }
  }

  func updateControllerRoster(_ connected: [(ObjectIdentifier, GameControllerModel)]) {
    maskLock.withLock {
      let active = Array(connected.prefix(portMasks.count))
      let identities = Set(active.map { $0.0 })
      var previous: [ObjectIdentifier: GameControllerKey] = [:]
      for port in devices.indices {
        if let id = devices[port], let profile = deviceProfiles[port], identities.contains(id) {
          previous[id] = profile.key
        }
      }
      var used = Set(previous.values)
      for port in devices.indices {
        let device = port < active.count ? active[port] : nil
        let identifier = device?.0
        if let (id, model) = device {
          let key = previous[id] ?? availableKey(for: model, used: used)
          used.insert(key)
          deviceProfiles[port] = GameControllerDevice(key: key, port: port)
        } else {
          deviceProfiles[port] = nil
        }
        guard identifier != devices[port] else { continue }
        devices[port] = identifier
        physicalMasks[port] = 0
        physicalStickDirections[port] = 0
        physicalSticks[port] = .zero
        portMasks[port] = 0
        if port == 0 {
          touchSticks = .zero
          cancelStartHoldLocked()
          televisionMenuPressed = false
        }
        pushLocked(port)
      }
    }
  }

  private func availableKey(for model: GameControllerModel, used: Set<GameControllerKey>) -> GameControllerKey {
    var slot = 0
    while used.contains(GameControllerKey(model: model, slot: slot)) { slot += 1 }
    return GameControllerKey(model: model, slot: slot)
  }

  private func remapLocked(_ mask: UInt16, port: Int) -> UInt16 {
    guard startPolicy != .flutter, let profile = deviceProfiles[port], let table = bindings[profile.key] else { return mask }
    return table.remap(mask)
  }

  private func refresh(pad: GCExtendedGamepad, port: Int, controllerID: ObjectIdentifier) {
    var mask: UInt16 = 0
    if pad.buttonA.isPressed { mask |= Pad.b }
    if pad.buttonB.isPressed { mask |= Pad.a }
    if pad.buttonX.isPressed { mask |= Pad.y }
    if pad.buttonY.isPressed { mask |= Pad.x }
    if pad.dpad.up.isPressed { mask |= Pad.up }
    if pad.dpad.down.isPressed { mask |= Pad.down }
    if pad.dpad.left.isPressed { mask |= Pad.left }
    if pad.dpad.right.isPressed { mask |= Pad.right }
    var stickDirections: UInt16 = 0
    if pad.leftThumbstick.up.isPressed { stickDirections |= Pad.up }
    if pad.leftThumbstick.down.isPressed { stickDirections |= Pad.down }
    if pad.leftThumbstick.left.isPressed { stickDirections |= Pad.left }
    if pad.leftThumbstick.right.isPressed { stickDirections |= Pad.right }
    if pad.leftShoulder.isPressed { mask |= Pad.l }
    if pad.rightShoulder.isPressed { mask |= Pad.r }
    if pad.leftTrigger.isPressed { mask |= Pad.l2 }
    if pad.rightTrigger.isPressed { mask |= Pad.r2 }
    if pad.leftThumbstickButton?.isPressed == true { mask |= Pad.l3 }
    if pad.rightThumbstickButton?.isPressed == true { mask |= Pad.r3 }
    let sticks = GameAnalogSticks(left: axes(pad.leftThumbstick), right: axes(pad.rightThumbstick))
    updatePhysicalInput(mask: mask, menu: pad.buttonMenu.isPressed,
                        options: pad.buttonOptions?.isPressed == true, port: port, controllerID: controllerID,
                        stickDirections: stickDirections, sticks: sticks)
  }

  private func axes(_ stick: GCControllerDirectionPad) -> GameAnalogAxes {
    // Apple reports positive up; Libretro reports positive down.
    GameAnalogAxes(normalizedX: Double(stick.xAxis.value), normalizedY: -Double(stick.yAxis.value))
  }

  func updatePhysicalInput(mask: UInt16, menu: Bool, options: Bool, port: Int, controllerID: ObjectIdentifier? = nil,
                           stickDirections: UInt16 = 0, sticks: GameAnalogSticks = .zero) {
    guard (0..<4).contains(port) else { return }
    guard let (previous, current, togglesMenu) = maskLock.withLock({ () -> (UInt16, UInt16, Bool)? in
      guard controllerID == nil || devices[port] == controllerID else { return nil }
      let previous = portMasks[port]
      physicalMasks[port] = mask
      physicalStickDirections[port] = stickDirections
      physicalSticks[port] = sticks
      var current = mappedPhysicalInputLocked(port)
      switch startPolicy {
      case .television:
        if options { current |= Pad.start }
      case .flutter, .nativeTouch:
        if menu { current |= Pad.start }
        if options { current |= Pad.select }
      }
      portMasks[port] = current
      let togglesMenu = port == 0 && updatePrimaryMenuLocked(menu, wasStartPressed: previous & Pad.start != 0)
      pushLocked(port)
      return (previous, current, togglesMenu)
    }) else { return }
    if togglesMenu { onMenuPressed?() }
    guard port == 0, previous != current, let onButton else { return }
    for bit in 0..<16 where (previous ^ current) & (1 << bit) != 0 {
      onButton(bit, current & (1 << bit) != 0)
    }
  }

  func setNativeMenuOpen(_ open: Bool) {
    maskLock.withLock {
      nativeMenuOpen = open
      if open { cancelStartHoldLocked() }
    }
  }

  private func updatePrimaryMenuLocked(_ pressed: Bool, wasStartPressed: Bool) -> Bool {
    switch startPolicy {
    case .flutter:
      return false
    case .television:
      let toggled = pressed && !televisionMenuPressed
      televisionMenuPressed = pressed
      return toggled
    case .nativeTouch:
      guard pressed != wasStartPressed else { return false }
      if pressed {
        if nativeMenuOpen { return true }
        scheduleStartHoldLocked()
      } else if startHold != nil {
        cancelStartHoldLocked()
        pulseLocked(index: 3, durationMs: 150)
      }
      return false
    }
  }

  private func scheduleStartHoldLocked() {
    cancelStartHoldLocked()
    let generation = startGeneration
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      let held = self.maskLock.withLock {
        guard generation == self.startGeneration, self.startHold != nil else { return false }
        self.startHold = nil
        return true
      }
      if held { self.onMenuPressed?() }
    }
    startHold = work
    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(1_500), execute: work)
  }

  private func cancelStartHoldLocked() {
    startGeneration &+= 1
    startHold?.cancel()
    startHold = nil
  }
}
