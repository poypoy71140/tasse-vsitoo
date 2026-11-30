import SwiftUI

/// Couleur d'une tasse (sert à dessiner son image dans la liste).
enum CupColor: String, Codable, CaseIterable, Identifiable {
    case blanc, dore, rouge, noir, bleu

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blanc: return "Blanc"
        case .dore: return "Doré"
        case .rouge: return "Rouge"
        case .noir: return "Noir"
        case .bleu: return "Bleu"
        }
    }

    var base: Color {
        switch self {
        case .blanc: return Color(white: 0.93)
        case .dore: return Color(red: 0.83, green: 0.68, blue: 0.21)
        case .rouge: return Color(red: 0.80, green: 0.10, blue: 0.12)
        case .noir: return Color(white: 0.15)
        case .bleu: return Color(red: 0.10, green: 0.30, blue: 0.75)
        }
    }

    var light: Color {
        switch self {
        case .blanc: return Color.white
        case .dore: return Color(red: 0.96, green: 0.86, blue: 0.50)
        case .rouge: return Color(red: 0.95, green: 0.30, blue: 0.30)
        case .noir: return Color(white: 0.35)
        case .bleu: return Color(red: 0.35, green: 0.55, blue: 0.95)
        }
    }

    var shade: Color {
        switch self {
        case .blanc: return Color(white: 0.70)
        case .dore: return Color(red: 0.62, green: 0.48, blue: 0.10)
        case .rouge: return Color(red: 0.50, green: 0.05, blue: 0.07)
        case .noir: return Color(white: 0.05)
        case .bleu: return Color(red: 0.05, green: 0.15, blue: 0.45)
        }
    }

    /// Couleur déduite du nom Bluetooth des trois tasses connues ; noir par défaut.
    static func guess(from name: String) -> CupColor {
        let lower = name.lowercased()
        if lower.contains("00ay3") { return .blanc }   // Hi-S3_PRO-121VR00Ay3I
        if lower.contains("00fem4") { return .dore }   // Hi-S3_PRO-121VR00FeM4
        if lower.contains("0c71") { return .rouge }    // S6-PLUS-0C71
        return .noir
    }
}

/// Petit dessin vectoriel d'une tasse, dans la couleur choisie.
struct MugView: View {
    let color: CupColor

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack {
                // anse
                RoundedRectangle(cornerRadius: w * 0.12)
                    .stroke(color.shade, lineWidth: w * 0.08)
                    .frame(width: w * 0.30, height: h * 0.46)
                    .position(x: w * 0.80, y: h * 0.54)
                // corps
                RoundedRectangle(cornerRadius: w * 0.10)
                    .fill(LinearGradient(colors: [color.light, color.base],
                                         startPoint: .leading,
                                         endPoint: .trailing))
                    .overlay(
                        RoundedRectangle(cornerRadius: w * 0.10)
                            .stroke(color.shade.opacity(0.6), lineWidth: 1)
                    )
                    .frame(width: w * 0.60, height: h * 0.74)
                    .position(x: w * 0.40, y: h * 0.58)
                // couvercle
                Capsule()
                    .fill(color.shade)
                    .frame(width: w * 0.64, height: h * 0.10)
                    .position(x: w * 0.40, y: h * 0.17)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

/// Icône de batterie selon le niveau.
func batterySymbolName(_ level: Int?, charging: Bool = false) -> String {
    if charging { return "battery.100.bolt" }
    guard let level = level else { return "battery.0" }
    if level >= 75 { return "battery.100" }
    if level >= 50 { return "battery.75" }
    if level >= 25 { return "battery.50" }
    return "battery.25"
}
