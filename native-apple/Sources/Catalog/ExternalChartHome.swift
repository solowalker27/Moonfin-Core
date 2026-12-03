import Foundation
import Observation

struct ExternalChartLocation: Equatable {
    let region: String?
    let language: String

    init(_ locale: Locale) {
        region = locale.region?.identifier
        language = locale.identifier(.bcp47)
    }
}

@MainActor @Observable
final class ExternalChartHome {
    struct Query: Equatable {
        let context: MoonbaseFeatureContext
        let charts: [ExternalChart]
        let location: ExternalChartLocation
    }

    private var availability: (MoonbaseFeatureContext, ExternalChartsAvailability)?
    private var query: Query?
    private var loadID: UUID?
    private var entries: [ExternalChart: [ExternalChartTitle]] = [:]

    func currentAvailability(for context: MoonbaseFeatureContext?) -> ExternalChartsAvailability? {
        guard let availability, availability.0 == context else { return nil }
        return availability.1
    }

    func charts(context: MoonbaseFeatureContext?, kidsMode: KidsModePolicy, custom: [ExternalHomeRow] = []) -> [ExternalChart] {
        guard let status = currentAvailability(for: context) else { return [] }
        return (ExternalChart.catalog + custom.map(\.chart)).filter { $0.isAvailable(status, kidsMode: kidsMode) }
    }

    func items(in chart: ExternalChart, matching query: Query?) -> [ExternalChartTitle] {
        guard query == self.query else { return [] }
        return entries[chart] ?? []
    }

    func discover(context: MoonbaseFeatureContext?) async {
        guard let context else { availability = nil; return }
        let result = try? await ExternalChartsClient(context: context).availability()
        guard !Task.isCancelled else { return }
        availability = result.map { (context, $0) }
    }

    func load(_ query: Query?, refresh: Bool = false) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        loadID = request
        if self.query != query {
            self.query = query
            entries.removeAll()
        }
        guard let query else { return }
        let client = ExternalChartsClient(context: query.context)
        for chart in query.charts {
            guard !Task.isCancelled, loadID == request else { return }
            if !refresh, entries[chart] != nil { continue }
            let items = try? await client.load(chart: chart, region: query.location.region, language: query.location.language,
                                               refresh: refresh)
            guard !Task.isCancelled, loadID == request else { return }
            if let items { entries[chart] = items }
        }
    }
}
