import SwiftUI

struct AdministrationTaskView: View {
    let client: ServerAdministrationClient
    let initial: AdministrationTask

    @State private var current: AdministrationTask?
    @State private var pendingRemoval: Int?
    @State private var adding = false
    @State private var busy = false
    @State private var error: String?
    @State private var refreshCount = 0

    private var task: AdministrationTask { current ?? initial }
    private var running: Bool { task.state?.caseInsensitiveCompare("Running") == .orderedSame }
    private var idle: Bool { task.state?.caseInsensitiveCompare("Idle") == .orderedSame }
    private var triggers: [AdministrationTaskTrigger] { task.triggers ?? [] }

    var body: some View {
        Form {
            Section("Task") {
                if let description = task.description, !description.isEmpty { Text(description) }
                if let state = task.state {
                    LabeledContent("Status", value: state)
                }
                if running, let progress = task.progress, progress.isFinite {
                    ProgressView(value: min(100, max(0, progress)), total: 100)
                        .accessibilityLabel("Task Progress")
                }
                if idle || running {
                    Button(running ? "Stop Task" : "Run Now", systemImage: running ? "stop.fill" : "play.fill") {
                        let start = !running
                        Task { await perform { try await client.setTaskRunning(start, id: task.id) } }
                    }
                    .disabled(busy || current == nil)
                }
            }
            if let result = task.lastStatus {
                Section("Last Execution") {
                    LabeledContent("Result", value: result)
                    if let date = task.lastStarted {
                        LabeledContent("Started") { Text(date, format: .dateTime.month().day().year().hour().minute()) }
                    }
                    if let date = task.lastEnded {
                        LabeledContent("Finished") { Text(date, format: .dateTime.month().day().year().hour().minute()) }
                    }
                    if let duration = task.lastDuration {
                        LabeledContent("Duration") {
                            Text(duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                        }
                    }
                    if let error = task.lastError {
                        Label(error, systemImage: "exclamationmark.circle")
                            .foregroundStyle(.red)
                    }
                }
            }
            Section("Triggers") {
                if triggers.isEmpty { Text("No triggers scheduled.").foregroundStyle(.secondary) }
                ForEach(Array(triggers.enumerated()), id: \.offset) { index, trigger in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(scheduleDescription(trigger))
                        if let limit = trigger.maximumRuntimeTicks, limit > 0 {
                            Text("Time limit \(runtimeDescription(limit))")
                                .foregroundStyle(.secondary)
                        }
                        if !trigger.isSystemEvent {
                            Button("Remove Trigger", systemImage: "trash", role: .destructive) { pendingRemoval = index }
                                .disabled(busy || current == nil)
                        }
                    }
                }
                Button("Add Trigger", systemImage: "plus") { adding = true }
                    .disabled(busy || current == nil)
            }
        }
        .navigationTitle(task.name)
        .toolbar {
            Button("Refresh", systemImage: "arrow.clockwise") { refreshCount += 1 }
                .disabled(busy)
        }
        .sheet(isPresented: $adding) {
            AdministrationTriggerEditor { trigger in
                let previous = triggers
                Task { await update(previous: previous, proposed: previous + [trigger]) }
            }
        }
        .confirmationDialog("Remove this trigger?", isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), titleVisibility: .visible) {
            Button("Remove Trigger", role: .destructive) {
                guard let index = pendingRemoval, triggers.indices.contains(index) else { return }
                pendingRemoval = nil
                let previous = triggers
                var proposed = previous
                proposed.remove(at: index)
                Task { await update(previous: previous, proposed: proposed) }
            }
        }
        .alert("Scheduled Task", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .task(id: refreshCount) { await refresh() }
        .task(id: running) {
            guard running else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
                if !busy { await refresh(showErrors: false) }
            }
        }
    }

    private func scheduleDescription(_ trigger: AdministrationTaskTrigger) -> String {
        switch trigger.kind {
        case .daily:
            return "Daily at \(timeDescription(trigger.timeOfDayTicks))"
        case .weekly:
            return "\(trigger.weekday?.title ?? "Weekly") at \(timeDescription(trigger.timeOfDayTicks))"
        case .interval:
            return "Every \(runtimeDescription(trigger.intervalTicks ?? 0))"
        case .startup:
            return "At Server Startup"
        case nil:
            return trigger.isSystemEvent ? "System Event" : trigger.type ?? "Server Trigger"
        }
    }

    private func timeDescription(_ ticks: Int64?) -> String {
        let minutes = min(1439, max(0, Int((ticks ?? 0) / AdministrationTaskTrigger.ticksPerMinute)))
        let calendar = Calendar.current
        let date = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
        return date.formatted(.dateTime.hour().minute())
    }

    private func runtimeDescription(_ ticks: Int64) -> String {
        let minutes = Double(ticks) / Double(AdministrationTaskTrigger.ticksPerMinute)
        if minutes >= 60 {
            return "\((minutes / 60).formatted(.number.precision(.fractionLength(0...2)))) hours"
        }
        return "\(minutes.formatted(.number.precision(.fractionLength(0...2)))) minutes"
    }

    private func update(previous: [AdministrationTaskTrigger], proposed: [AdministrationTaskTrigger]) async {
        await perform { try await client.updateTaskTriggers(id: task.id, previous: previous, proposed: proposed) }
    }

    private func perform(_ operation: () async throws -> Void) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await operation()
            await refresh()
        } catch AdministrationTaskError.staleSchedule {
            await refresh(showErrors: false)
            error = AdministrationTaskError.staleSchedule.localizedDescription
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refresh(showErrors: Bool = true) async {
        do {
            let latest = try await client.task(id: initial.id)
            try Task.checkCancellation()
            current = latest
        } catch where !Task.isCancelled && showErrors {
            current = nil
            self.error = error.localizedDescription
        } catch {}
    }
}

private struct AdministrationTriggerEditor: View {
    let add: (AdministrationTaskTrigger) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind = AdministrationTaskTrigger.Kind.daily
    @State private var weekday = AdministrationTaskTrigger.Weekday.sunday
    @State private var hour = 0
    @State private var minute = 0
    @State private var intervalMinutes = 15
    @State private var runtimeMinutes = 0

    var body: some View {
        NavigationStack {
            Form {
                Picker("Schedule", selection: $kind) {
                    ForEach(AdministrationTaskTrigger.Kind.allCases) { Text($0.title).tag($0) }
                }
                if kind == .weekly {
                    Picker("Day", selection: $weekday) {
                        ForEach(AdministrationTaskTrigger.Weekday.allCases) { Text($0.title).tag($0) }
                    }
                }
                if kind == .daily || kind == .weekly {
                    Picker("Hour", selection: $hour) {
                        ForEach(0..<24, id: \.self) { Text($0.formatted()).tag($0) }
                    }
                    Picker("Minute", selection: $minute) {
                        ForEach(0..<60, id: \.self) { Text($0.formatted()).tag($0) }
                    }
                }
                if kind == .interval {
                    #if os(tvOS)
                    Picker("Repeat Interval", selection: $intervalMinutes) {
                        ForEach([1, 5, 10, 15, 30, 60, 120, 360, 720, 1440], id: \.self) {
                            Text("\($0) Minutes").tag($0)
                        }
                    }
                    #else
                    Stepper("Repeat Every \(intervalMinutes) Minutes", value: $intervalMinutes, in: 1...1440)
                    #endif
                }
                #if os(tvOS)
                Picker("Time Limit", selection: $runtimeMinutes) {
                    Text("No Time Limit").tag(0)
                    ForEach([15, 30, 60, 90, 120, 360, 720, 1440], id: \.self) {
                        Text("\($0) Minutes").tag($0)
                    }
                }
                #else
                Stepper(runtimeMinutes == 0 ? "No Time Limit" : "Stop After \(runtimeMinutes) Minutes",
                        value: $runtimeMinutes, in: 0...1440, step: 15)
                #endif
            }
            .navigationTitle("Add Trigger")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        add(AdministrationTaskTrigger(kind: kind, hour: hour, minute: minute, weekday: weekday,
                                                      intervalMinutes: intervalMinutes, runtimeMinutes: runtimeMinutes))
                        dismiss()
                    }
                }
            }
        }
    }
}
