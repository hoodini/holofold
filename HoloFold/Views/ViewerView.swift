import SwiftUI

struct ViewerView: View {
    let exhibit: Exhibit
    let store: HologramStore
    let close: () -> Void

    @State private var model = StageModel()
    @State private var showControls = true
    @State private var lastTouch = Date.now
    @State private var showWallpaper = false
    @State private var spinStart: Float?
    @GestureState private var drag: CGSize?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            StageView(exhibit: exhibit, model: model)
                .modifier(FoldReader(model: model))
                .ignoresSafeArea()
                .accessibilityElement()
                .accessibilityLabel("Hologram")
            touchLayer
            if showControls { controls.transition(.opacity) } else if model.cameraOnFloor, model.status == .searching {
                // Without the camera there is no depth, so this one hint outlives the controls.
                statusChip.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false).transition(.opacity)
            }
        }
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            model.look = exhibit.look
            model.start()
            UIApplication.shared.isIdleTimerDisabled = true
            #if DEBUG
            Debug.apply(to: model)
            if Debug.hidesControls { showControls = false }
            #endif
        }
        .onDisappear {
            model.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.start() } else if phase == .background { model.stop() }
        }
        .onChange(of: model.look) { _, look in
            lastTouch = .now
            if case .photo(let hologram) = exhibit { store.setLook(look, for: hologram) }
        }
        // Dark glass makes the illusion, so the controls leave on their own.
        .task(id: lastTouch) {
            guard !voiceOver, (try? await Task.sleep(for: .seconds(6))) != nil, !showWallpaper else { return }
            withAnimation(.easeOut(duration: 0.5)) { showControls = false }
        }
        .sheet(isPresented: $showWallpaper, onDismiss: { lastTouch = .now }) {
            WallpaperSheet(exhibit: exhibit, look: model.look)
        }
    }

    private var touchLayer: some View {
        GeometryReader { proxy in
            Color.clear.contentShape(Rectangle())
                // GestureState also resets when the system cancels the drag, for example when the display turns.
                .gesture(DragGesture(minimumDistance: 8).updating($drag) { g, drag, _ in drag = g.translation })
                .onChange(of: drag) { _, drag in
                    // A figure has a back, so a finger turns it around. A photo can only be looked at from the side.
                    if case .solid = exhibit {
                        guard let drag else { spinStart = nil; return }
                        let start = spinStart ?? model.spin
                        spinStart = start
                        model.spin = start + Float(drag.width / proxy.size.width) * .pi * 1.5
                        return
                    }
                    let reach = min(proxy.size.width, proxy.size.height) / 2
                    model.eye.touched(drag.map { [Float(max(-1, min(1, $0.width / reach))), Float(max(-1, min(1, -$0.height / reach)))] })
                }
                .onTapGesture {
                    withAnimation(.snappy) { showControls.toggle() }
                    lastTouch = .now
                }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    // MARK: - Controls

    private var controls: some View {
        GeometryReader { proxy in
            // In a fold the controls stay on one half: the floor of a table stage, the right page of a book.
            let fold = activeFold(proxy)
            let area: CGRect = {
                let all = CGRect(origin: .zero, size: proxy.size)
                guard let fold else { return all }
                return fold.width >= fold.height
                    ? CGRect(x: 0, y: fold.maxY, width: all.width, height: all.height - fold.maxY)
                    : CGRect(x: fold.maxX, y: 0, width: all.width - fold.maxX, height: all.height)
            }()
            ZStack(alignment: .top) {
                HStack {
                    Button("Back", systemImage: "chevron.backward", action: close)
                        .labelStyle(.iconOnly)
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 48, height: 48)
                        .neonGlass(24)
                    Spacer()
                    statusChip
                }
                .padding(16)
                .frame(width: proxy.size.width)

                dock
                    .frame(maxWidth: 430)
                    .padding(16)
                    .frame(width: area.width, height: area.height, alignment: .bottom)
                    .environment(\.layoutDirection, Neon.isHebrew ? .rightToLeft : .leftToRight)
                    .position(x: area.midX, y: area.midY)
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .foregroundStyle(.white)
        .tint(.white)
    }

    private func activeFold(_ proxy: GeometryProxy) -> CGRect? {
        guard #available(iOS 27.1, *) else { return nil }
        return proxy.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).first?.frame
    }

    private var statusChip: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(model.status == .tracking ? Neon.cyan : Neon.secondary.opacity(0.6))
                .frame(width: 8, height: 8)
                .shadow(color: model.status == .tracking ? Neon.cyan : .clear, radius: 6)
            Text(statusText).font(Neon.text(14))
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
        .neonGlass(18)
        .animation(.snappy, value: model.status)
    }

    private var statusText: LocalizedStringKey {
        if model.cameraOnFloor, model.status == .searching { return "Turn the phone around, the camera is on the table" }
        return switch model.status {
        case .tracking: "Following your eyes"
        case .searching, .off: "Looking for your eyes"
        case .denied: "Camera off - drag to look around"
        case .unavailable: "No camera here - drag to look around"
        }
    }

    private var dock: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                ForEach(HoloStyle.allCases) { style in
                    let on = model.look.style == style
                    Button { withAnimation(.snappy) { model.look.style = style } } label: {
                        VStack(spacing: 4) {
                            Image(systemName: style.symbol).font(.system(size: 18, weight: .medium))
                            Text(style.title).font(Neon.text(13, strong: on))
                        }
                        .frame(maxWidth: .infinity, minHeight: 54)
                        .foregroundStyle(on ? .black : .white)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(on ? .white : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            HStack(spacing: 14) {
                Image(systemName: "square.2.layers.3d").accessibilityHidden(true)
                Slider(value: $model.look.depth, in: 0.15...1) { Text("Depth") }
                    .tint(Neon.cyan)
            }
            HStack(spacing: 10) {
                Button { withAnimation(.snappy) { model.look.glasses.toggle() } } label: {
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(model.look.glasses ? .black : .white)
                        .frame(width: 56, height: 48)
                        .background(Capsule().fill(model.look.glasses ? Neon.cyanText : Neon.panelRaised))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Red and cyan glasses")
                .accessibilityAddTraits(model.look.glasses ? .isSelected : [])
                if case .photo = exhibit {
                    Button { withAnimation(.snappy) { model.look.isolated.toggle() } } label: {
                        Label(model.look.isolated ? "Subject only" : "Whole scene", systemImage: model.look.isolated ? "person.fill" : "photo.fill")
                            .font(Neon.text(15, strong: true))
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .background(Capsule().fill(Neon.panelRaised))
                    }
                    .buttonStyle(.plain)
                }
                Button { showWallpaper = true } label: {
                    Label("Wallpaper", systemImage: "iphone")
                        .font(Neon.text(15, strong: true))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .neonGlass(30)
    }
}

extension HoloStyle {
    var title: LocalizedStringKey {
        switch self {
        case .natural: "Real"
        case .hologram: "Hologram"
        case .particles: "Particles"
        }
    }
    var symbol: String {
        switch self {
        case .natural: "camera.filters"
        case .hologram: "light.beacon.max"
        case .particles: "circle.hexagongrid.fill"
        }
    }
}
