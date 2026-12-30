import AVFoundation
import SwiftUI
import UIKit

@main
struct IPCameraApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    @StateObject private var streamer = CameraStreamer()

    var body: some View {
        VStack(spacing: 16) {
            Text("IP Camera 640×480")
                .font(.headline)

            PreviewView(session: streamer.session)
                .frame(width: 320, height: 240)
                .background(Color.black)
                .cornerRadius(8)

            Text(streamer.statusText)
                .font(.subheadline)
                .foregroundColor(.secondary)

            if let ip = streamer.ipAddress {
                VStack(alignment: .leading, spacing: 8) {
                    Text("单帧抓拍")
                        .font(.caption).foregroundColor(.secondary)
                    Text("http://\(ip):8080/shot.jpg")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                    Text("MJPEG 视频流")
                        .font(.caption).foregroundColor(.secondary)
                    Text("http://\(ip):8080/videofeed")
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding()
                .background(Color(.secondarySystemBackground))
                .cornerRadius(8)
            }

            Text("请保持应用在前台，并与电脑处于同一 Wi-Fi")
                .font(.footnote)
                .foregroundColor(.secondary)

            Spacer()
        }
        .padding()
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true // 屏幕常亮
            streamer.start()
        }
    }
}

struct PreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewUIView {
        let view = PreviewUIView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewUIView, context: Context) {}

    final class PreviewUIView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }
}
