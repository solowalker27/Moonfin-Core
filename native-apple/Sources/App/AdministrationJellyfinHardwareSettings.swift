import Foundation

enum AdministrationJellyfinHardwareMode: String, CaseIterable, Sendable {
    case none, amf, nvenc, qsv, vaapi, rkmpp, videotoolbox, v4l2m2m

    enum Codec: String, CaseIterable, Sendable {
        case h264, hevc, mpeg1 = "mpeg1video", mpeg2 = "mpeg2video", mpeg4, vc1, vp8, vp9, av1

        var title: String {
            switch self {
            case .h264: "H.264"
            case .hevc: "HEVC"
            case .mpeg1: "MPEG-1"
            case .mpeg2: "MPEG-2"
            case .mpeg4: "MPEG-4"
            case .vc1: "VC-1"
            case .vp8: "VP8"
            case .vp9: "VP9"
            case .av1: "AV1"
            }
        }
    }

    var title: String {
        switch self {
        case .none: "None"
        case .amf: "AMD AMF"
        case .nvenc: "Nvidia NVENC"
        case .qsv: "Intel Quicksync (QSV)"
        case .vaapi: "Video Acceleration API (VAAPI)"
        case .rkmpp: "Rockchip MPP (RKMPP)"
        case .videotoolbox: "Apple VideoToolBox"
        case .v4l2m2m: "Video4Linux2 (V4L2)"
        }
    }

    var codecs: [Codec] {
        switch self {
        case .none: []
        case .amf, .qsv: [.h264, .hevc, .mpeg2, .vc1, .vp8, .vp9, .av1]
        case .nvenc, .vaapi: [.h264, .hevc, .mpeg2, .mpeg4, .vc1, .vp8, .vp9, .av1]
        case .rkmpp: [.h264, .hevc, .mpeg1, .mpeg2, .mpeg4, .vp8, .vp9, .av1]
        case .videotoolbox: [.h264, .hevc, .vp8, .vp9, .av1]
        case .v4l2m2m: [.h264]
        }
    }

    static let dependentFields = Set(allCases.flatMap(\.modeDependentFields))

    var modeDependentFields: Set<AdministrationEncodingField> {
        fields.union(toneMappingFields)
    }

    var fields: Set<AdministrationEncodingField> {
        guard self != .none else { return [] }
        var fields: Set<AdministrationEncodingField> = [.hardwareEncoding, .hardwareDecodingCodecs]
        if [.amf, .nvenc, .qsv, .vaapi, .rkmpp].contains(self) {
            fields.formUnion([.hevc10Bit, .vp910Bit])
        }
        if [.nvenc, .qsv, .vaapi].contains(self) {
            fields.formUnion([.hevcRext10Bit, .hevcRext12Bit])
        }
        if self == .qsv || self == .vaapi {
            fields.formUnion([.h264LowPower, .hevcLowPower])
        }
        switch self {
        case .qsv: fields.formUnion([.qsvDevice, .preferNativeDecoder])
        case .vaapi: fields.insert(.vaapiDevice)
        case .nvenc: fields.insert(.enhancedNvdec)
        default: break
        }
        return fields
    }

    var toneMappingFields: Set<AdministrationEncodingField> {
        let software: Set<AdministrationEncodingField> = [.toneAlgorithm, .toneRange, .toneDesaturation, .tonePeak, .toneParameter]
        let accelerated = software.union([.toneMapping, .toneMode])
        switch self {
        case .none: return software
        case .amf, .nvenc, .rkmpp: return accelerated
        case .qsv, .vaapi: return accelerated.union([.vppToneMapping, .vppBrightness, .vppContrast])
        case .videotoolbox: return accelerated.union([.videoToolboxToneMapping])
        case .v4l2m2m: return []
        }
    }

    func projectedCodecs(original: [String], draft: [String]) -> [String] {
        let available = Set(codecs.map(\.rawValue))
        let selected = Set(draft)
        let initial = Set(original)
        var result = original.filter { !available.contains($0) || selected.contains($0) }
        for codec in draft where available.contains(codec) && !initial.contains(codec) && !result.contains(codec) {
            result.append(codec)
        }
        return result
    }
}
