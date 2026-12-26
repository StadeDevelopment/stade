import AVFoundation
import SwiftUI
import UIKit

enum CameraAccess: Equatable {
    case ready
    case undecided
    case denied
    case missing

    static var current: CameraAccess {
        guard AVCaptureDevice.default(for: .video) != nil else { return .missing }
        return switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: .ready
        case .notDetermined: .undecided
        default: .denied
        }
    }

    static func request() async -> CameraAccess {
        guard current == .undecided else { return current }
        return await AVCaptureDevice.requestAccess(for: .video) ? .ready : .denied
    }
}

struct CodeScanner: UIViewRepresentable {
    let onCode: @MainActor (String) -> Void

    func makeCoordinator() -> Reader { Reader(onCode) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = context.coordinator.session
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {}

    static func dismantleUIView(_ view: Preview, coordinator: Reader) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Reader: NSObject, AVCaptureMetadataOutputObjectsDelegate, @unchecked Sendable {
        let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "dev.stade.scanner")
        private let onCode: @MainActor (String) -> Void

        init(_ onCode: @escaping @MainActor (String) -> Void) { self.onCode = onCode }

        func start() {
            queue.async { [self] in
                guard session.inputs.isEmpty, let camera = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input)
                else { return }
                let output = AVCaptureMetadataOutput()
                session.beginConfiguration()
                session.addInput(input)
                if session.canAddOutput(output) {
                    session.addOutput(output)
                    output.setMetadataObjectsDelegate(self, queue: .main)
                    if output.availableMetadataObjectTypes.contains(.qr) { output.metadataObjectTypes = [.qr] }
                }
                session.commitConfiguration()
                session.startRunning()
            }
        }

        func stop() {
            queue.async { [self] in session.stopRunning() }
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection
        ) {
            guard let text = objects.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first else { return }
            MainActor.assumeIsolated { onCode(text) }
        }
    }
}
