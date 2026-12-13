import Foundation
import SwiftUI

struct AchievementEmojiCatalog {
    enum Category: String, CaseIterable, Identifiable {
        case smileys = "Smileys & Emotion"
        case people = "People & Body"
        case animals = "Animals & Nature"
        case food = "Food & Drink"
        case travel = "Travel & Places"
        case activities = "Activities"
        case objects = "Objects"
        case symbols = "Symbols"
        case flags = "Flags"

        var id: Self { self }

        var title: LocalizedStringKey {
            switch self {
            case .smileys: "Smileys & Emotion"
            case .people: "People & Body"
            case .animals: "Animals & Nature"
            case .food: "Food & Drink"
            case .travel: "Travel & Places"
            case .activities: "Activities"
            case .objects: "Objects"
            case .symbols: "Symbols"
            case .flags: "Flags"
            }
        }
    }

    struct Entry: Equatable, Identifiable {
        let category: Category
        let symbol: String
        let name: String

        var id: String { symbol }
        fileprivate var hasSkinTone: Bool { symbol.unicodeScalars.contains { (0x1F3FB...0x1F3FF).contains($0.value) } }
        fileprivate var unmodifiedSymbol: String {
            String(String.UnicodeScalarView(symbol.unicodeScalars.filter {
                !(0x1F3FB...0x1F3FF).contains($0.value) && $0.value != 0xFE0F
            }))
        }
    }

    static let bundled: Self = {
        guard let url = Bundle.main.url(forResource: "ChatEmoji16", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return Self("") }
        return Self(text)
    }()

    let entries: [Entry]
    private let bySymbol: [String: Entry]
    private let variantsByBase: [String: [Entry]]
    private let baseByVariant: [String: String]

    private init(_ data: String) {
        entries = data.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let fields = line.split(separator: "\t", maxSplits: 2)
            guard fields.count == 3, let category = Category(rawValue: String(fields[0])) else { return nil }
            return Entry(category: category, symbol: String(fields[1]), name: String(fields[2]))
        }
        bySymbol = Dictionary(entries.map { ($0.symbol, $0) }, uniquingKeysWith: { first, _ in first })
        let unmodified = entries.filter { !$0.hasSkinTone }
        let glyphs = Dictionary(unmodified.map { ($0.unmodifiedSymbol, $0.symbol) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(unmodified.map { ($0.name, $0.symbol) }, uniquingKeysWith: { first, _ in first })
        var variants: [String: [Entry]] = [:]
        var bases: [String: String] = [:]
        for entry in entries where entry.hasSkinTone {
            // Some multitone pairs (such as handshake) use a different Unicode sequence from their base emoji.
            let baseName = entry.name.split(separator: ":", maxSplits: 1).first.map(String.init)
            if let base = glyphs[entry.unmodifiedSymbol] ?? baseName.flatMap({ names[$0] }) {
                variants[base, default: []].append(entry)
                bases[entry.symbol] = base
            }
        }
        variantsByBase = variants
        baseByVariant = bases
    }

    func matching(_ query: String, category: Category?) -> [Entry] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let terms = search.split(whereSeparator: \.isWhitespace)
        let candidates = entries.filter { category == nil || $0.category == category }
        guard !terms.isEmpty else { return candidates.filter { baseByVariant[$0.symbol] == nil } }
        let matches = candidates.filter { entry in
            entry.symbol == search || terms.allSatisfy { entry.name.localizedStandardContains(String($0)) }
        }
        let matchedSymbols = Set(matches.map(\.symbol))
        return matches.filter { entry in
            guard let base = baseByVariant[entry.symbol] else { return true }
            return !matchedSymbols.contains(base)
        }
    }

    func variants(for entry: Entry) -> [Entry] { variantsByBase[baseByVariant[entry.symbol] ?? entry.symbol] ?? [] }

    func entries(for symbols: [String]) -> [Entry] { symbols.compactMap { bySymbol[$0] } }
}

struct AchievementEmojiRecents {
    private var byProfile: [String: [String]]
    private static let limit = 30

    init(data: Data) {
        byProfile = (try? JSONDecoder().decode([String: [String]].self, from: data)) ?? [:]
    }

    var data: Data { (try? JSONEncoder().encode(byProfile)) ?? Data() }

    func symbols(for profile: String) -> [String] { Array((byProfile[profile] ?? []).prefix(Self.limit)) }

    mutating func record(_ entry: AchievementEmojiCatalog.Entry, for profile: String) {
        guard !profile.isEmpty else { return }
        var recent = symbols(for: profile)
        recent.removeAll { $0 == entry.symbol }
        recent.insert(entry.symbol, at: 0)
        byProfile[profile] = Array(recent.prefix(Self.limit))
    }
}

enum AchievementEmojiEditing {
    enum Action {
        case insert(String)
        case delete
    }

    static func apply(_ action: Action, to text: String, selection: Range<String.Index>?) -> (text: String, caret: String.Index)? {
        var range = selection ?? text.endIndex..<text.endIndex
        guard range.lowerBound == text.endIndex || text.indices.contains(range.lowerBound),
              range.upperBound == text.endIndex || text.indices.contains(range.upperBound) else { return nil }
        let replacement: String
        switch action {
        case .insert(let symbol):
            guard !symbol.isEmpty else { return nil }
            replacement = symbol
        case .delete:
            if range.isEmpty {
                guard range.lowerBound > text.startIndex else { return nil }
                range = text.index(before: range.lowerBound)..<range.upperBound
            }
            replacement = ""
        }
        let beforeCaret = String(text[..<range.lowerBound]) + replacement
        let adjusted = beforeCaret + text[range.upperBound...]
        guard replacement.isEmpty || AchievementPlainText.caption(adjusted) != nil else { return nil }
        let rawCaret = String.Index(utf16Offset: beforeCaret.utf16.count, in: adjusted)
        let caret = adjusted.indices.first(where: { $0 >= rawCaret }) ?? adjusted.endIndex
        return (adjusted, caret)
    }
}

#if os(iOS)
struct AchievementEmojiButton: View {
    private struct Target {
        var text: String
        var range: Range<String.Index>?
    }

    @Binding var text: String
    @Binding var selection: TextSelection?
    let profileID: String
    let enabled: Bool
    let endEditing: () -> Void

    @AppStorage("achievementChatRecentEmoji") private var recentData = Data()
    @State private var presented = false
    @State private var target: Target?

    var body: some View {
        Button("Emoji", systemImage: "face.smiling") {
            let range: Range<String.Index>?
            if case .selection(let selected) = selection?.indices { range = selected } else { range = nil }
            target = Target(text: text, range: range)
            endEditing()
            presented = true
        }
        .labelStyle(.iconOnly)
        .disabled(!enabled)
        .accessibilityIdentifier("achievements.messages.openEmoji")
        .sheet(isPresented: $presented, onDismiss: restoreSelection) {
            let catalog = AchievementEmojiCatalog.bundled
            let recents = AchievementEmojiRecents(data: recentData)
            AchievementEmojiPalette(catalog: catalog, recents: catalog.entries(for: recents.symbols(for: profileID)), draft: text) { entry in
                if apply(.insert(entry.symbol)) {
                    var recents = AchievementEmojiRecents(data: recentData)
                    recents.record(entry, for: profileID)
                    recentData = recents.data
                }
            } deleteBackward: {
                _ = apply(.delete)
            }
        }
        .onChange(of: enabled) { _, allowed in
            if !allowed { presented = false }
        }
    }

    private func apply(_ action: AchievementEmojiEditing.Action) -> Bool {
        guard enabled, let target, text == target.text,
              let result = AchievementEmojiEditing.apply(action, to: target.text, selection: target.range) else { return false }
        text = result.text
        self.target = Target(text: result.text, range: result.caret..<result.caret)
        return true
    }

    private func restoreSelection() {
        defer { target = nil }
        guard enabled, let target, text == target.text, let range = target.range else { return }
        selection = range.isEmpty ? TextSelection(insertionPoint: range.lowerBound) : TextSelection(range: range)
    }
}

private struct AchievementEmojiPalette: View {
    typealias Catalog = AchievementEmojiCatalog

    let catalog: Catalog
    let recents: [Catalog.Entry]
    let draft: String
    let insert: (Catalog.Entry) -> Void
    let deleteBackward: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searchPresented = false
    @State private var category: Catalog.Category?

    init(catalog: Catalog, recents: [Catalog.Entry], draft: String,
         insert: @escaping (Catalog.Entry) -> Void, deleteBackward: @escaping () -> Void) {
        self.catalog = catalog
        self.recents = recents
        self.draft = draft
        self.insert = insert
        self.deleteBackward = deleteBackward
        _category = State(initialValue: recents.isEmpty ? .smileys : nil)
    }

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !isSearching {
                    Picker("Emoji Category", selection: $category) {
                        Text("Recent Emoji").tag(nil as Catalog.Category?)
                        ForEach(Catalog.Category.allCases) { category in
                            Text(category.title).tag(Optional(category))
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .accessibilityIdentifier("achievements.messages.emojiCategory")
                }
                let rows = !isSearching && category == nil ? recents : catalog.matching(query, category: isSearching ? nil : category)
                if rows.isEmpty {
                    if isSearching {
                        ContentUnavailableView.search(text: query)
                    } else {
                        ContentUnavailableView("No recent emoji", systemImage: "clock")
                    }
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
                            ForEach(rows) { entry in
                                let variants = catalog.variants(for: entry)
                                if variants.isEmpty {
                                    emoji(entry)
                                } else {
                                    emoji(entry)
                                        .contextMenu {
                                            ForEach(variants) { variant in
                                                Button { choose(variant) } label: {
                                                    Text(verbatim: "\(variant.symbol) \(variant.name)")
                                                }
                                                .accessibilityLabel(Text(verbatim: variant.name))
                                            }
                                        }
                                }
                            }
                        }
                        .padding(.horizontal)
                    }
                    .id(category)
                    .scrollDismissesKeyboard(.interactively)
                }
            }
            .navigationTitle("Emoji")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search emoji"))
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !draft.isEmpty {
                    Text(verbatim: draft)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.bar)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Delete Last Character", systemImage: "delete.left", action: deleteBackward)
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("achievements.messages.emojiBackspace")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.accessibilityIdentifier("achievements.messages.closeEmoji")
                }
            }
        }
    }

    private func choose(_ entry: Catalog.Entry) {
        insert(entry)
        searchPresented = false
    }

    private func emoji(_ entry: Catalog.Entry) -> some View {
        Button { choose(entry) } label: {
            Text(verbatim: entry.symbol)
                .font(.title2)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: entry.name))
    }
}
#endif
