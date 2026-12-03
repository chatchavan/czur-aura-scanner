import Foundation

/// Still sizes of the Aura family and CZUR's nominal resolution for them (from CZUR Scanner 5.5.1's
/// device_config_compact.json). All share USB 04fc:1101 and a 1536x1152 preview; the device type comes from a
/// vendor query, so until that is decoded we identify the model by the largest camera format.
public struct AuraModel: Sendable, Equatable {
    public var stillWidth: Int
    public var stillHeight: Int
    /// CZUR's "ActualDPI" for this sensor over its scan area (to be replaced by our own calibration).
    public var dpi: Int
    public var names: String

    public static let all: [AuraModel] = [
        AuraModel(stillWidth: 4320, stillHeight: 3240, dpi: 234, names: "Aura / Aura Pro / Aura Home / Aura X Pro (14 MP)"),
        AuraModel(stillWidth: 4608, stillHeight: 3456, dpi: 250, names: "Aura / Aura Plus / Aura Max / Aura Edu (16 MP)"),
        AuraModel(stillWidth: 4896, stillHeight: 3672, dpi: 265, names: "Aura / Aura S / Aura Plus / Aura Max (18 MP)"),
        AuraModel(stillWidth: 5248, stillHeight: 3936, dpi: 284, names: "Aura Plus / Max / Pro / S Pro (20 MP)"),
        AuraModel(stillWidth: 5696, stillHeight: 4272, dpi: 308, names: "Aura X Plus (24 MP)"),
    ]

    public static let previewSize = (width: 1536, height: 1152)

    public static func matching(width: Int, height: Int) -> AuraModel? {
        all.first { $0.stillWidth == width && $0.stillHeight == height }
    }

    /// Nominal dpi for an image of this width (scaled from the closest model), 250 when unknown.
    public static func dpi(forImageWidth w: Int) -> Int {
        guard let m = all.min(by: { abs($0.stillWidth - w) < abs($1.stillWidth - w) }) else { return 250 }
        return max(50, Int((Double(m.dpi) * Double(w) / Double(m.stillWidth)).rounded()))
    }
}
