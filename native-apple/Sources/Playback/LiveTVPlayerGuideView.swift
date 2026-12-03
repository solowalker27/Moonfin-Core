import SwiftUI

struct LiveTVOnNowSchedule {
    let current: LiveTVProgram?
    let next: LiveTVProgram?
    let refreshDate: Date

    init(programs: [LiveTVProgram], channelID: String, at now: Date) {
        let entries = programs.compactMap { program -> (program: LiveTVProgram, start: Date, end: Date)? in
            guard !program.id.isEmpty, program.channelID == channelID,
                  let start = program.start, let end = program.end, start < end, now < end else { return nil }
            return (program, start, end)
        }.sorted { lhs, rhs in
            lhs.start == rhs.start ? lhs.program.id < rhs.program.id : lhs.start < rhs.start
        }
        let currentEntry = entries.first { $0.start <= now }
        let nextEntry = entries.first { $0.start > now }
        current = currentEntry?.program
        next = nextEntry?.program
        refreshDate = [currentEntry?.end, nextEntry?.start, now.addingTimeInterval(60)].compactMap { $0 }.min()
            ?? now.addingTimeInterval(60)
    }
}

struct LiveTVPlayerGuideView: View {
    let client: LiveTVClient
    let channelID: String
    let selectChannel: (LiveTVItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var schedule: LiveTVOnNowSchedule?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let schedule {
                    VStack(alignment: .leading, spacing: 10) {
                        if let current = schedule.current {
                            programLink(current, label: "On Now", icon: "play.circle", identifier: "playback.guide.current")
                        }
                        if let next = schedule.next {
                            programLink(next, label: "Up Next", icon: "clock", identifier: "playback.guide.next")
                        }
                        if schedule.current == nil, schedule.next == nil {
                            Text("No Program Information").foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                }
                LiveTVGuideView(client: client, currentChannelID: channelID, tune: selectChannel)
            }
            .navigationTitle("Program Guide")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .accessibilityIdentifier("playback.guide.close")
                }
            }
            .task(id: channelID) { await loadPrograms() }
        }
    }

    private func programLink(_ program: LiveTVProgram, label: LocalizedStringKey, icon: String,
                             identifier: String) -> some View {
        NavigationLink {
            LiveTVProgramView(client: client, program: program, tune: { dismiss() }, requiresFreshSchedule: true)
        } label: {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(program.title).font(.headline)
                    if let start = program.start, let end = program.end, start < end {
                        Text(start..<end, format: Date.IntervalFormatStyle(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } icon: {
                Image(systemName: icon)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier(identifier)
    }

    private func loadPrograms() async {
        var programs: [LiveTVProgram] = []
        while !Task.isCancelled {
            if schedule != nil {
                schedule = LiveTVOnNowSchedule(programs: programs, channelID: channelID, at: .now)
            }
            do {
                let loaded = try await client.playerGuidePrograms(channelID: channelID, at: .now)
                try Task.checkCancellation()
                programs = loaded
            } catch where Task.isCancelled {
                return
            } catch {
                // The guide can still use previously loaded airings until their scheduled end.
            }
            let updated = LiveTVOnNowSchedule(programs: programs, channelID: channelID, at: .now)
            schedule = updated
            let delay = max(0.1, updated.refreshDate.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
        }
    }
}
