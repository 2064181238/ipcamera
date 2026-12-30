import AVFoundation
import CoreImage
import Foundation
import UIKit

/// 640x480@30fps 采集，持续编码 JPEG，仅保留最新一帧（无队列积压，保证低延迟）。
final class CameraStreamer: NSObject, ObservableObject, FrameSource {
    let session = AVCaptureSession()

    @Published var ipAddress: String?
    @Published var statusText = "启动中…"

    private let videoQueue = DispatchQueue(label: "camera.video")
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    private let lock = NSLock()
    private var latestJPEG: Data?
    private var frameSeq: UInt64 = 0
    private var subscribers: [UUID: (Data, UInt64) -> Void] = [:]

    private let server = HTTPServer(port: 8080)

    // MARK: - 启动

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            configureAndRun()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted {
                    self.configureAndRun()
                } else {
                    DispatchQueue.main.async { self.statusText = "相机权限被拒绝，请在设置中允许" }
                }
            }
        default:
            statusText = "相机权限被拒绝，请在设置中允许"
        }
    }

    private func configureAndRun() {
        videoQueue.async {
            self.session.beginConfiguration()
            self.session.sessionPreset = .vga640x480

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                  let input = try? AVCaptureDeviceInput(device: device),
                  self.session.canAddInput(input) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.statusText = "无法打开后置相机" }
                return
            }
            self.session.addInput(input)

            if (try? device.lockForConfiguration()) != nil {
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
                device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
                device.unlockForConfiguration()
            }

            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
            output.setSampleBufferDelegate(self, queue: self.videoQueue)
            guard self.session.canAddOutput(output) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async { self.statusText = "无法创建视频输出" }
                return
            }
            self.session.addOutput(output)
            if let conn = output.connection(with: .video) {
                conn.videoOrientation = .landscapeRight // 输出横向 640x480
            }
            self.session.commitConfiguration()
            self.session.startRunning()

            self.server.source = self
            self.server.start()

            let ip = Self.getWiFiIPAddress()
            DispatchQueue.main.async {
                self.ipAddress = ip
                self.statusText = ip == nil ? "运行中（未获取到 Wi-Fi IP，请确认已连接 Wi-Fi）" : "运行中 640×480 @30fps"
            }
        }
    }

    // MARK: - FrameSource

    func currentFrame() -> (data: Data, seq: UInt64)? {
        lock.lock()
        defer { lock.unlock() }
        guard let jpeg = latestJPEG else { return nil }
        return (jpeg, frameSeq)
    }

    func addSubscriber(_ callback: @escaping (Data, UInt64) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        subscribers[id] = callback
        lock.unlock()
        return id
    }

    func removeSubscriber(_ id: UUID) {
        lock.lock()
        subscribers.removeValue(forKey: id)
        lock.unlock()
    }

    // MARK: - IP 地址

    static func getWiFiIPAddress() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0 else { return nil }
        defer { freeifaddrs(ifaddr) }
        var ptr = ifaddr
        while let p = ptr {
            let interface = p.pointee
            if interface.ifa_addr.pointee.sa_family == UInt8(AF_INET),
               String(cString: interface.ifa_name) == "en0" {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(interface.ifa_addr, socklen_t(interface.ifa_addr.pointee.sa_len),
                            &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                address = String(cString: host)
            }
            ptr = interface.ifa_next
        }
        return address
    }
}

// MARK: - 逐帧编码

extension CameraStreamer: AVCaptureVideoDataOutputSampleBufferDelegate {
    func captureOutput(_ output: AVCaptureOutput,
                       didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let jpeg = ciContext.jpegRepresentation(
            of: image,
            colorSpace: colorSpace,
            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7]
        ) else { return }

        lock.lock()
        frameSeq += 1
        latestJPEG = jpeg
        let seq = frameSeq
        let callbacks = Array(subscribers.values)
        lock.unlock()

        for callback in callbacks {
            callback(jpeg, seq)
        }
    }
}
