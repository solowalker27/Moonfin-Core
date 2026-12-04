import SwiftUI

struct LibraryAlphabetPicker: View {
    let jump: (String) -> Void

    var body: some View {
        VStack(spacing: CatalogLayout.spacing) {
            Text("Jump to Letter")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7)) {
                ForEach(LibraryAlphabet.letters, id: \.self) { letter in
                    Button {
                        jump(letter)
                    } label: {
                        Text(letter).frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .accessibilityLabel(LibraryAlphabet.label(for: letter))
                    .accessibilityIdentifier("catalog.alphabet.pick.\(letter)")
                }
            }
            Button {
                jump(LibraryAlphabet.all)
            } label: {
                Label(LibraryAlphabet.label(for: LibraryAlphabet.all), systemImage: "arrow.up.to.line")
                    .frame(maxWidth: .infinity, minHeight: 34)
                    .contentShape(.rect)
            }
            .accessibilityIdentifier("catalog.alphabet.pick.ALL")
        }
        .padding()
        #if os(tvOS)
        .buttonStyle(.card)
        .frame(width: 640)
        #else
        .buttonStyle(.bordered)
        .frame(width: 320)
        #endif
    }
}

#if os(iOS)
struct LibraryAlphabetRail: View {
    let jump: (String) -> Void
    @State private var dragLetter: String?

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ForEach(LibraryAlphabet.letters, id: \.self) { letter in
                    Button {
                        jump(letter)
                    } label: {
                        Text(letter)
                            .font(.caption2.weight(letter == dragLetter ? .bold : .medium))
                            .foregroundStyle(letter == dragLetter ? Color.primary : Color.accentColor)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(.rect)
                    }
                    .accessibilityLabel(LibraryAlphabet.label(for: letter))
                    .accessibilityIdentifier("catalog.alphabet.rail.\(letter)")
                }
            }
            .buttonStyle(.plain)
            .background(.regularMaterial, in: .capsule)
            .simultaneousGesture(DragGesture(minimumDistance: 4)
                .onChanged { position in
                    guard geometry.size.height > 0 else { return }
                    let letters = LibraryAlphabet.letters
                    let fraction = min(max(0, position.location.y / geometry.size.height), 1)
                    let index = min(Int(fraction * CGFloat(letters.count)), letters.count - 1)
                    let letter = letters[index]
                    guard letter != dragLetter else { return }
                    dragLetter = letter
                    jump(letter)
                }
                .onEnded { _ in dragLetter = nil })
        }
        .frame(width: 30)
        .frame(maxHeight: 530)
        .padding(.vertical, 4)
    }
}
#endif
