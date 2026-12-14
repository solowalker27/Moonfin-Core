import Foundation
import SwiftUI

enum AdministrationEmbyCodecDirection: String, CaseIterable, Sendable {
    case decoder = "Decoder"
    case encoder = "Encoder"

    var title: LocalizedStringResource {
        switch self {
        case .decoder: LocalizedStringResource("Preferred hardware decoders")
        case .encoder: LocalizedStringResource("Preferred hardware encoders")
        }
    }
}

struct AdministrationEmbyCodecIdentity: Equatable, Sendable {
    let id: String
    let direction: AdministrationEmbyCodecDirection
    let mediaType: String

    func sharesGroup(with other: Self) -> Bool {
        direction == other.direction && mediaType == other.mediaType
    }
}

enum AdministrationEmbyCodecMovement: Int, Sendable {
    case up = -1
    case down = 1
}

enum AdministrationEmbyCodecEdit: Sendable {
    case enabled(AdministrationEmbyCodecIdentity, Bool)
    case move(AdministrationEmbyCodecIdentity, AdministrationEmbyCodecMovement, expectedGroup: [String])
}

struct AdministrationEmbyHardwareCodec: Decodable, Sendable {
    let id: String?
    let name: String?
    let direction: String?
    let mediaType: String?
    let hardware: Bool?
    let defaultPriority: Int?
    let enabledByDefault: Bool?

    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", direction = "Direction", mediaType = "MediaTypeName"
        case hardware = "IsHardwareCodec", defaultPriority = "DefaultPriority", enabledByDefault = "IsEnabledByDefault"
    }
}

enum AdministrationEmbyCodecPlan {
    case clear
    case seed([AdministrationEmbyHardwareCodec])

    func configurations(from saved: Any?) throws -> [[String: Any]] {
        switch self {
        case .clear:
            return []
        case .seed(let codecs):
            let original: [[String: Any]]
            if saved == nil || saved is NSNull {
                original = []
            } else {
                guard let entries = saved as? [[String: Any]] else { throw AdministrationConfigurationError.changed }
                original = entries
            }
            var seen = Set(original.compactMap { $0["CodecId"] as? String })
            let additions: [[String: Any]] = codecs.compactMap { codec in
                guard codec.hardware == true, let id = codec.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
                return ["CodecId": id, "Priority": original.isEmpty ? codec.defaultPriority ?? 0 : 0,
                        "IsEnabled": original.isEmpty && codec.enabledByDefault == true]
            }
            return original + additions
        }
    }
}

struct AdministrationEmbyCodecRow: Identifiable, Equatable {
    var id: String { identity.id }
    let identity: AdministrationEmbyCodecIdentity
    let name: String
    let priority: Double
    let enabled: Bool
}

struct AdministrationEmbyCodecDraft {
    private struct IndexedRow {
        let index: Int
        let catalogueIndex: Int
        let row: AdministrationEmbyCodecRow
    }

    private let catalogue: [AdministrationEmbyHardwareCodec]
    private(set) var records: [[String: Any]]

    init(catalogue: [AdministrationEmbyHardwareCodec], saved: Any?) throws {
        self.catalogue = catalogue.filter { $0.hardware == true }
        records = try AdministrationEmbyCodecPlan.seed(catalogue).configurations(from: saved)
    }

    var rows: [AdministrationEmbyCodecRow] { indexedRows.map(\.row) }

    private var indexedRows: [IndexedRow] {
        let positions = Dictionary(grouping: records.indices) { records[$0]["CodecId"] as? String }
        let advertised = Dictionary(grouping: catalogue, by: \.id)
        let visible: [IndexedRow] = catalogue.enumerated().compactMap { offset, codec in
            guard let id = codec.id, advertised[id]?.count == 1, let matches = positions[id], matches.count == 1,
                  let index = matches.first, let direction = codec.direction.flatMap(AdministrationEmbyCodecDirection.init(rawValue:)),
                  let mediaType = codec.mediaType, !mediaType.isEmpty else { return nil }
            let identity = AdministrationEmbyCodecIdentity(id: id, direction: direction, mediaType: mediaType)
            let row = AdministrationEmbyCodecRow(identity: identity, name: codec.name ?? id,
                                                priority: (records[index]["Priority"] as? NSNumber)?.doubleValue ?? 0,
                                                enabled: records[index]["IsEnabled"] as? Bool == true)
            return IndexedRow(index: index, catalogueIndex: offset, row: row)
        }
        return visible.sorted { left, right in
            let a = left.row.identity
            let b = right.row.identity
            if a.direction != b.direction { return a.direction.rawValue < b.direction.rawValue }
            if a.mediaType != b.mediaType { return a.mediaType < b.mediaType }
            if left.row.priority != right.row.priority { return left.row.priority > right.row.priority }
            return left.catalogueIndex < right.catalogueIndex
        }
    }

    mutating func apply(_ edits: [AdministrationEmbyCodecEdit]) throws {
        for edit in edits {
            let visible = indexedRows
            switch edit {
            case .enabled(let identity, let enabled):
                guard let row = visible.first(where: { $0.row.identity == identity }) else {
                    throw AdministrationConfigurationError.changed
                }
                records[row.index]["IsEnabled"] = enabled
            case .move(let identity, let movement, let expectedGroup):
                var group = visible.filter { $0.row.identity.sharesGroup(with: identity) }
                guard group.map(\.row.id) == expectedGroup,
                      let offset = group.firstIndex(where: { $0.row.identity == identity }),
                      group.indices.contains(offset + movement.rawValue) else {
                    throw AdministrationConfigurationError.changed
                }
                group.swapAt(offset, offset + movement.rawValue)
                for (priority, row) in group.enumerated() {
                    records[row.index]["Priority"] = 100 - priority
                }
            }
        }
    }
}

struct AdministrationEmbyCodecControls: View {
    let rows: [AdministrationEmbyCodecRow]
    let stage: (AdministrationEmbyCodecEdit) -> Void

    var body: some View {
        ForEach(AdministrationEmbyCodecDirection.allCases, id: \.self) { direction in
            let codecs = rows.filter { $0.identity.direction == direction }
            if !codecs.isEmpty {
                Section {
                    ForEach(codecs) { codec in
                        codecRow(codec, group: codecs.filter { $0.identity.sharesGroup(with: codec.identity) }.map(\.id))
                    }
                } header: {
                    Text(direction.title)
                }
            }
        }
    }

    private func codecRow(_ codec: AdministrationEmbyCodecRow, group: [String]) -> some View {
        let identifier = "admin.emby.encoding.codec.\(codec.id)"
        return HStack {
            Toggle(isOn: Binding(get: { codec.enabled }, set: { stage(.enabled(codec.identity, $0)) })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: codec.name)
                    Text(verbatim: codec.identity.mediaType)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("\(identifier).enabled")

            Button("Move Up", systemImage: "arrow.up") { stage(.move(codec.identity, .up, expectedGroup: group)) }
                .disabled(group.first == codec.id)
                .accessibilityHint(Text(verbatim: codec.name))
                .accessibilityIdentifier("\(identifier).moveUp")
            Button("Move Down", systemImage: "arrow.down") { stage(.move(codec.identity, .down, expectedGroup: group)) }
                .disabled(group.last == codec.id)
                .accessibilityHint(Text(verbatim: codec.name))
                .accessibilityIdentifier("\(identifier).moveDown")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }
}
