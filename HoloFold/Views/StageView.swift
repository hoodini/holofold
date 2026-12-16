import MetalKit
import SwiftUI
import simd

/// Shared between the viewer screen and the render loop.
@MainActor @Observable
final class StageModel {
    let eye = ViewerEye()
    @ObservationIgnored let tracker: EyeTracker
    var status = EyeTracker.Status.off
    var pose = Pose.window
    var look = Look()
    /// Radians the viewer has turned a figure by hand.
    @ObservationIgnored var spin: Float = 0
    /// The camera is in one half only. On the half that lies on the table it sees the ceiling, not the viewer.
    var cameraOnFloor = false

    @ObservationIgnored var hingeDegrees: Float = 180
    @ObservationIgnored var fold: CGRect?
    @ObservationIgnored var lens: CGPoint?

    init() {
        tracker = EyeTracker(eye: eye)
        tracker.onStatus = { [weak self] in self?.status = $0 }
    }

    func start() { eye.start(); tracker.start() }
    func stop() { eye.stop(); tracker.stop() }
}

/// The Metal view that fills the whole display, across both halves.
struct StageView: UIViewRepresentable {
    let exhibit: Exhibit
    let model: StageModel

    func makeCoordinator() -> Loop { Loop(model: model) }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: HoloRenderer.shared.device)
        view.colorPixelFormat = HoloRenderer.colour
        view.depthStencilPixelFormat = HoloRenderer.depth
        view.sampleCount = HoloRenderer.samples
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 120
        view.delegate = context.coordinator
        view.isUserInteractionEnabled = false
        context.coordinator.load(exhibit)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}

    @MainActor final class Loop: NSObject, MTKViewDelegate {
        private let model: StageModel
        private var content: HoloContent?
        private var born: Double?
        private let began = CACurrentMediaTime()
        private var stage: Stage?
        #if DEBUG
        private var logged = 0.0, frames = 0
        #endif

        init(model: StageModel) { self.model = model }

        func load(_ exhibit: Exhibit) {
            Task {
                content = try? await Task.detached { try HoloRenderer.shared.content(for: exhibit) }.value
                born = CACurrentMediaTime()
            }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            let size = view.bounds.size
            guard size.width > 1, size.height > 1, let window = view.window?.windowScene else { return }
            let screen = window.screen
            let phone = UIDevice.current.userInterfaceIdiom == .phone
            // The Duo measures 4.367 x 6.209 inches at 669 x 951 points; other iPhones are within 0.2% of that.
            let metresPerPoint: Float = phone ? 0.0001658 : min(screen.bounds.width, screen.bounds.height) < 780 ? 0.0001558 : 0.0001924
            let stage = Stage.make(size: size, fold: model.fold, hingeDegrees: model.hingeDegrees, metresPerPoint: metresPerPoint)
            if self.stage?.pose != stage.pose { model.eye.reset(); if model.pose != stage.pose { model.pose = stage.pose } }
            if self.stage != stage {
                self.stage = stage
            }
            let onFloor = stage.pose == .tabletop && (model.lens?.y ?? 0) > (model.fold?.midY ?? .infinity)
            if model.cameraOnFloor != onFloor { model.cameraOnFloor = onFloor }
            model.tracker.update(.init(stage: stage, lens: model.lens, orientation: window.effectiveGeometry.interfaceOrientation,
                                       inner: phone && min(screen.bounds.width, screen.bounds.height) > 600))

            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let commands = HoloRenderer.shared.queue.makeCommandBuffer(),
                  let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
            let now = CACurrentMediaTime()
            let (eye, source) = model.eye.step(stage: stage, now: now)
            #if DEBUG
            if now - logged > 1 {
                logged = now
                print("eye: \(source) cm=\(eye * 100) rest=\(stage.restEye * 100) pose=\(stage.pose) hinge=\(model.hingeDegrees) status=\(model.status) fps=\(frames)")
                frames = 0
            }
            frames += 1
            #endif
            if let content, let born {
                let reveal = UIAccessibility.isReduceMotionEnabled ? 1 : Float(min((now - born) / 1.3, 1))
                HoloRenderer.shared.draw(content, stage: stage, eye: eye, look: model.look, spin: model.spin, reveal: reveal, time: UIAccessibility.isReduceMotionEnabled ? 0 : Float(now - began),
                                         pixelsPerPoint: view.drawableSize.width / size.width, into: encoder)
            }
            encoder.endEncoding()
            commands.present(drawable)
            commands.commit()
        }
    }
}

/// Feeds the hinge, the fold and the camera position to the stage. The only code that uses the iPhone Duo APIs.
struct FoldReader: ViewModifier {
    let model: StageModel

    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content
                .onHingeChange { _, context in
                    model.hingeDegrees = Float(context.hinge?.angle.degrees ?? 180)
                }
                .background {
                    GeometryReader { proxy in
                        let fold = proxy.reservedRegions(kind: .division, layoutDirectionBehavior: .fixed).first?.frame
                        // The under-display camera is the smallest covered area; the others are corners of the status bar.
                        let lens = proxy.reservedRegions(kind: .occlusion, options: .includeInactive, layoutDirectionBehavior: .fixed)
                            .map(\.frame).min { $0.width * $0.height < $1.width * $1.height }
                        Color.clear
                            .onChange(of: fold, initial: true) { model.fold = fold }
                            .onChange(of: lens, initial: true) {
                                model.lens = lens.map { CGPoint(x: $0.midX, y: $0.midY) }
                                #if DEBUG
                                print("stage: size=\(proxy.size) fold=\(String(describing: fold)) lens=\(String(describing: lens)) all=\(proxy.reservedRegions(kind: .occlusion, options: .includeInactive, layoutDirectionBehavior: .fixed).map { ($0.frame, $0.margins, $0.isActive) })")
                                #endif
                            }
                    }
                    .ignoresSafeArea()
                }
        } else {
            content
        }
    }
}
