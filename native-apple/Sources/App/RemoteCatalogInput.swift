import SwiftUI

enum RemoteCatalogDirection: Equatable {
    case up, down, left, right
}

struct RemoteSearchEdit: Equatable {
    let value: String
    let inputID: String?
    let revision: Int?
}

struct RemoteSearchInput {
    let inputID: String?
    private(set) var text = ""
    private(set) var updateID = UUID()
    private var revision = -1

    init(inputID: String?) { self.inputID = inputID }

    mutating func accept(_ edit: RemoteSearchEdit) -> Bool {
        if let incoming = edit.inputID {
            guard incoming == inputID, let next = edit.revision, next > revision else { return false }
            revision = next
        }
        text = edit.value
        updateID = UUID()
        return true
    }
}

struct RemoteCatalogFocusTarget {
    let id: String
    let frame: CGRect

    static func next(after currentID: String?, moving direction: RemoteCatalogDirection, among targets: [Self]) -> String? {
        let visible = targets.filter { !$0.frame.isEmpty && !$0.frame.isInfinite }
        guard let current = visible.first(where: { $0.id == currentID }) else {
            return visible.min {
                ($0.frame.minY, $0.frame.minX, $0.id) < ($1.frame.minY, $1.frame.minX, $1.id)
            }?.id
        }

        let candidates = visible.compactMap { target -> (id: String, score: CGFloat)? in
            let x = target.frame.midX - current.frame.midX
            let y = target.frame.midY - current.frame.midY
            let distances: (forward: CGFloat, across: CGFloat) = switch direction {
            case .up: (-y, abs(x))
            case .down: (y, abs(x))
            case .left: (-x, abs(y))
            case .right: (x, abs(y))
            }
            guard distances.forward > 1 else { return nil }
            return (target.id, distances.forward + distances.across * 3)
        }
        return candidates.min { ($0.score, $0.id) < ($1.score, $1.id) }?.id ?? current.id
    }
}

@MainActor @Observable
final class RemoteCatalogFocus {
    private(set) var selected: String?
    @ObservationIgnored private var targets: [String: (target: RemoteCatalogFocusTarget, activate: () -> Void)] = [:]
    @ObservationIgnored private var resetRoute: (() -> Void)?
    @ObservationIgnored private var popRoute: (() -> Bool)?
    @ObservationIgnored private var resetPending = false
    @ObservationIgnored private var routeAtRoot: (() -> Bool)?
    var isAtRoot: Bool { routeAtRoot?() ?? true }

    func install(reset: @escaping () -> Void, pop: @escaping () -> Bool, isAtRoot: @escaping () -> Bool) {
        resetRoute = reset
        popRoute = pop
        routeAtRoot = isAtRoot
        if resetPending { self.reset() }
    }

    func uninstall() {
        resetRoute = nil
        popRoute = nil
        routeAtRoot = nil
        targets.removeAll()
        selected = nil
    }

    func reset() {
        resetPending = resetRoute == nil
        resetRoute?()
        selected = nil
    }

    func back() -> Bool {
        selected = nil
        return popRoute?() ?? false
    }

    func register(_ id: String, frame: CGRect, activate: @escaping () -> Void) {
        targets[id] = (RemoteCatalogFocusTarget(id: id, frame: frame), activate)
    }

    func remove(_ id: String) {
        targets[id] = nil
        if selected == id { selected = nil }
    }

    func move(_ direction: RemoteCatalogDirection) {
        selected = RemoteCatalogFocusTarget.next(after: selected, moving: direction, among: targets.values.map(\.target))
    }

    func select() {
        guard let selected, let target = targets[selected] else { return }
        target.activate()
    }
}

extension EnvironmentValues {
    @Entry var remoteCatalogFocus: RemoteCatalogFocus?
}

struct RemoteCatalogTileFocus: ViewModifier {
    let activate: () -> Void
    @Environment(\.remoteCatalogFocus) private var guide
    @State private var key = UUID().uuidString
    @State private var frame = CGRect.zero
    @State private var visible = true
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        if let guide {
            let selected = guide.selected == key
            content
                .focused($focused)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 13)
                            .strokeBorder(.tint, lineWidth: 3)
                            .allowsHitTesting(false)
                    }
                }
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { value in
                    frame = value
                    if visible { guide.register(key, frame: value, activate: activate) }
                }
                .onScrollVisibilityChange(threshold: 0.2) { value in
                    visible = value
                    if value { guide.register(key, frame: frame, activate: activate) }
                    else { guide.remove(key) }
                }
                .onChange(of: selected) { _, selected in focused = selected }
                .onDisappear { guide.remove(key) }
        } else {
            content
        }
    }
}
