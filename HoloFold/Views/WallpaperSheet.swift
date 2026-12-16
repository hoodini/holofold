import SwiftUI

struct WallpaperSheet: View {
    let exhibit: Exhibit
    let look: Look

    @State private var working: WallpaperExporter.Kind?
    @State private var saved: WallpaperExporter.Kind?
    @State private var problem: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let saved { done(saved) } else { choose }
            }
            .padding(24)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.white)
        .presentationBackground(Neon.background)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(working != nil)
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private var choose: some View {
        Text("Make it your wallpaper").font(Neon.display(30))
        option(.live, symbol: "livephoto", title: "Living", detail: "A Live Photo. The hologram sways when the phone wakes.")
        option(.still, symbol: "gyroscope", title: "Tilt", detail: "A still for Apple's Spatial Scene. It moves when you tilt the phone.")
        Text("iOS does not let wallpapers use the camera, so only the app follows your eyes.")
            .font(Neon.text(14)).foregroundStyle(Neon.secondary)
        if let problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").font(Neon.text(15)).foregroundStyle(Neon.cyanText)
        }
    }

    private func option(_ kind: WallpaperExporter.Kind, symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        Button { save(kind) } label: {
            HStack(spacing: 16) {
                Group {
                    if working == kind { ProgressView().tint(.white) } else { Image(systemName: symbol).font(.system(size: 24)).foregroundStyle(Neon.gradient) }
                }
                .frame(width: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(Neon.text(18, strong: true))
                    Text(detail).font(Neon.text(15)).foregroundStyle(Neon.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Neon.panel))
        }
        .buttonStyle(.plain)
        .disabled(working != nil)
        .opacity(working == nil || working == kind ? 1 : 0.4)
    }

    @ViewBuilder private func done(_ kind: WallpaperExporter.Kind) -> some View {
        Text("Saved to Photos").font(Neon.display(30))
        Text("Apple leaves the last step to you:").font(Neon.text(16)).foregroundStyle(Neon.secondary)
        step(1, "Open Settings, then Wallpaper, then Add New Wallpaper")
        step(2, "Tap Photos and pick the hologram")
        step(3, kind == .live ? "Make sure the Live button is on" : "Turn on the Spatial Scene button")
        step(4, "Tap Add")
        Button("Done") { dismiss() }.buttonStyle(NeonPill(ring: false)).padding(.top, 4)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(number, format: .number).font(Neon.text(18, strong: true)).foregroundStyle(Neon.cyanText).frame(width: 18)
            Text(text).font(Neon.text(17))
        }
    }

    private func save(_ kind: WallpaperExporter.Kind) {
        working = kind
        problem = nil
        Task {
            do {
                try await WallpaperExporter.save(exhibit, look: look, as: kind)
                withAnimation(.snappy) { saved = kind }
            } catch { problem = error.localizedDescription }
            working = nil
        }
    }
}
