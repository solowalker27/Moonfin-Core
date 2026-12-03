#if os(iOS)
import SwiftUI

struct ReaderAppearanceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReaderAppearance
    let onSave: (ReaderAppearance) -> Void

    init(appearance: ReaderAppearance, onSave: @escaping (ReaderAppearance) -> Void) {
        _draft = State(initialValue: appearance)
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("Page Theme", selection: $draft.theme) {
                    ForEach(ReaderAppearance.Theme.allCases, id: \.self) { theme in
                        Text(theme.rawValue.capitalized).tag(theme)
                    }
                }
                .accessibilityIdentifier("bookReader.appearance.theme")
                Section("Text") {
                    Stepper(value: $draft.sizePercent, in: 80...180, step: 10) {
                        LabeledContent("Text Size", value: "\(draft.sizePercent)%")
                    }
                    Picker("Typeface", selection: $draft.typeface) {
                        ForEach(ReaderAppearance.Typeface.allCases, id: \.self) { typeface in
                            Text(typeface.title).tag(typeface)
                        }
                    }
                    Toggle("Bold Text", isOn: $draft.bold)
                }
                Section("Layout") {
                    Picker("Line Spacing", selection: $draft.lineSpacing) {
                        ForEach(ReaderAppearance.LineSpacing.allCases, id: \.self) { spacing in
                            Text(spacing.rawValue.capitalized).tag(spacing)
                        }
                    }
                    Picker("Margins", selection: $draft.margins) {
                        ForEach(ReaderAppearance.Margins.allCases, id: \.self) { margin in
                            Text(margin.rawValue.capitalized).tag(margin)
                        }
                    }
                    Toggle("Justified Text", isOn: $draft.justified)
                }
                Button("Restore Publisher Appearance") { draft = ReaderAppearance() }
            }
            .navigationTitle("Reading Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onSave(draft)
                        dismiss()
                    }
                    .accessibilityIdentifier("bookReader.appearance.done")
                }
            }
        }
    }
}
#endif
