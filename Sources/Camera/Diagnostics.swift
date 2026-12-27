import AVFoundation
import UIKit

/// Отчёт о том, что камеры этого телефона умеют на самом деле, и журнал последних событий.
enum Diagnostics {
    static func report() -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        var lines = ["Кадр \(version), \(modelCode()), iOS \(UIDevice.current.systemVersion)", ""]
        lines.append("ЖУРНАЛ")
        lines.append(EventLog.currentText())
        lines.append("ПРОШЛЫЙ ЗАПУСК")
        lines.append(EventLog.previousText())
        for position in [AVCaptureDevice.Position.back, .front] {
            for device in cameras(position) {
                lines += ["", "\(device.localizedName) (\(position == .back ? "сзади" : "спереди"))"]
                lines += describe(device)
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func cameras(_ position: AVCaptureDevice.Position) -> [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [
                .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
                .builtInUltraWideCamera, .builtInTelephotoCamera, .builtInTrueDepthCamera
            ],
            mediaType: .video,
            position: position
        ).devices
    }

    private static func describe(_ device: AVCaptureDevice) -> [String] {
        let switches = device.virtualDeviceSwitchOverVideoZoomFactors.map(\.stringValue)
        var lines: [String] = []
        if !switches.isEmpty {
            lines.append("переключение объективов: \(switches.joined(separator: ", "))")
        }
        var seen = Set<String>()
        for format in device.formats {
            let line = describe(format)
            // Одинаковые по возможностям режимы не повторяем.
            if seen.insert(line).inserted { lines.append(line) }
        }
        return lines
    }

    private static func describe(_ format: AVCaptureDevice.Format) -> String {
        let size = format.formatDescription.dimensions
        let rate = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
        let photo = format.supportedMaxPhotoDimensions.last
        var parts = ["\(size.width)×\(size.height) до \(Int(rate)) к/с"]
        if CaptureFormats.isHDR(format) { parts.append("HDR") }
        if format.supportedColorSpaces.contains(.appleLog) { parts.append("Log") }
        if format.isCinematicVideoCaptureSupported {
            let range = format.videoFrameRateRangeForCinematicVideo
            parts.append("кино \(Int(range?.minFrameRate ?? 0))–\(Int(range?.maxFrameRate ?? 0)) к/с")
        }
        if let photo { parts.append("фото \(photo.width)×\(photo.height)") }
        return parts.joined(separator: ", ")
    }

    private static func modelCode() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }
}
