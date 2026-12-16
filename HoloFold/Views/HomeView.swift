import PhotosUI
import SwiftUI

struct HomeView: View {
    let store: HologramStore
    let open: (Exhibit) -> Void

    @State private var picked: PhotosPickerItem?
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        GeometryReader { proxy in
            let fit = max(2, Int((proxy.size.width / 210).rounded()))
            let columns = fit.isMultiple(of: 2) ? fit : fit + 1 // an even count keeps the fold in a gutter
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    header
                    heading("Out of the screen", "Full 3D figures that stand in front of the glass")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
                        ForEach(Solid.all) { solid in SolidCard(solid: solid) { open(.solid(solid)) } }
                    }
                    heading("Your photos", nil)
                    if store.items.isEmpty { empty } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 14) {
                            ForEach(store.items) { item in
                                HologramCard(hologram: item) { open(.photo(item)) }
                                    .contextMenu {
                                        Button("Delete", systemImage: "trash", role: .destructive) { withAnimation { store.delete(item) } }
                                    }
                            }
                        }
                    }
                    Link("Privacy: nothing leaves this device", destination: URL(string: "https://github.com/hoodini/holofold/blob/main/PRIVACY.md")!)
                        .font(Neon.text(14)).foregroundStyle(Neon.secondary).frame(minHeight: 44)
                }
                .padding(20)
            }
        }
        .background { StudioBackdrop() }
        .foregroundStyle(.white)
        .overlay { if working { Making() } }
        .animation(.easeOut(duration: 0.3), value: working)
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            Task { await make(item) }
        }
        .alert("That did not work", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") {}
        } message: { Text(problem ?? "") }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                Image("Phoenix").resizable().scaledToFit().frame(width: 34, height: 34)
                Text(verbatim: "HOLOFOLD").font(.custom("InterTight-SemiBold", size: 13)).tracking(3.4)
            }
            .accessibilityElement(children: .combine)
            (Text("Any photo. ") + Text("A hologram.").foregroundStyle(Neon.gradient))
                .font(Neon.display(44))
                .tracking(Neon.isHebrew ? -0.8 : -1.8)
                .fixedSize(horizontal: false, vertical: true)
            PhotosPicker(selection: $picked, matching: .images) {
                Label("Choose a photo", systemImage: "photo.badge.plus")
            }
            .buttonStyle(NeonPill())
            .disabled(working)
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.top, 8)
    }

    private func heading(_ title: LocalizedStringKey, _ detail: LocalizedStringKey?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Neon.display(26)).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(Neon.text(15)).foregroundStyle(Neon.secondary) }
        }
        .padding(.top, 4)
        .padding(.bottom, -12)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "laptopcomputer").font(.system(size: 34, weight: .light)).foregroundStyle(Neon.gradient)
                .accessibilityHidden(true)
            Text("Fold to a right angle and stand it on a table").font(Neon.text(20, strong: true))
            Text("The front camera finds your eyes, and the picture stands up out of the fold. Nothing leaves the phone.")
                .font(Neon.text(16)).foregroundStyle(Neon.secondary)
        }
        .padding(22)
        .frame(maxWidth: 560, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Neon.panel.opacity(0.85)))
    }

    private func make(_ item: PhotosPickerItem) async {
        working = true
        defer { working = false }
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else { throw HologramError.unreadable }
            let hologram = try await store.make(from: data)
            open(.photo(hologram))
        } catch { problem = error.localizedDescription }
    }
}

private struct HologramCard: View {
    let hologram: Hologram
    let action: () -> Void
    @State private var image: UIImage?

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(0.8, contentMode: .fit)
                .overlay {
                    if let image { Image(uiImage: image).resizable().scaledToFill().transition(.opacity) } else { Neon.panel }
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.08)))
        }
        .buttonStyle(CardPress())
        .accessibilityLabel(Text("Hologram from \(hologram.info.created.formatted(date: .abbreviated, time: .shortened))"))
        .task {
            let url = hologram.url("front.jpg")
            let loaded = await Task.detached { UIImage(contentsOfFile: url.path)?.preparingThumbnail(of: CGSize(width: 700, height: 700 / CGFloat(hologram.info.aspect))) }.value
            withAnimation { image = loaded }
        }
    }
}

private struct SolidCard: View {
    let solid: Solid
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Color.clear
                .aspectRatio(0.8, contentMode: .fit)
                .overlay {
                    if let url = Bundle.main.url(forResource: "\(solid.id)-card", withExtension: "jpg"), let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else { Neon.panel }
                }
                .overlay { LinearGradient(colors: [.clear, Neon.background.opacity(0.88)], startPoint: UnitPoint(x: 0.5, y: 0.66), endPoint: .bottom) }
                .overlay(alignment: .bottomLeading) {
                    Text(solid.title).font(Neon.text(17, strong: true)).multilineTextAlignment(.leading).padding(14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.08)))
        }
        .buttonStyle(CardPress())
    }
}

private struct CardPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Neon.gradient, lineWidth: 2).opacity(configuration.isPressed ? 1 : 0))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(duration: 0.3), value: configuration.isPressed)
    }
}

/// Shown for the second or two it takes to measure a photo.
private struct Making: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        ZStack {
            Neon.background.opacity(0.82).ignoresSafeArea()
            VStack(spacing: 22) {
                TimelineView(.animation(paused: reduceMotion)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    ZStack {
                        ForEach(0..<5) { i in
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Neon.gradient, lineWidth: 1.5)
                                .frame(width: 84, height: 108)
                                .opacity(0.25 + 0.75 * pow(max(0, sin(t * 3 - Double(i) * 0.8)), 2))
                                .offset(x: CGFloat(i - 2) * 14, y: CGFloat(2 - i) * 8)
                        }
                    }
                    .rotation3DEffect(.degrees(18), axis: (0, 1, 0))
                }
                .frame(height: 150)
                Text("Measuring depth").font(Neon.text(18, strong: true))
            }
        }
        .accessibilityElement(children: .combine)
    }
}
