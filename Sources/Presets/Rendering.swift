import CoreImage
import Metal

enum ColorSpaces {
    static let displayP3 = named(CGColorSpace.displayP3)
    /// Линейное пространство с запасом выше белого: в нём живут HDR-света.
    static let working = named(CGColorSpace.extendedLinearDisplayP3)
    static let videoSDR = named(CGColorSpace.itur_709)
    static let videoHDR = named(CGColorSpace.itur_2100_HLG)

    private static func named(_ name: CFString) -> CGColorSpace {
        CGColorSpace(name: name) ?? CGColorSpaceCreateDeviceRGB()
    }
}

enum Rendering {
    /// Общие настройки точности: половинная плавающая точка, чтобы не терять света и плавность неба.
    private static let options: [CIContextOption: Any] = [
        .cacheIntermediates: false,
        .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue),
        .workingColorSpace: ColorSpaces.working
    ]

    static func makeContext() -> CIContext {
        CIContext(options: options)
    }

    static func makeContext(queue: MTLCommandQueue) -> CIContext {
        CIContext(mtlCommandQueue: queue, options: options)
    }
}
