import Foundation

struct Preset: Identifiable, Codable, Equatable {
    var id: Int
    var name: String
    var temp: Int
    var symbol: String
}

/// Préréglages enregistrés dans l'app (la tasse ne les connaît pas :
/// choisir un préréglage envoie simplement une température).
final class PresetStore: ObservableObject {
    @Published var items: [Preset] {
        didSet { save() }
    }

    private let key = "presets.v1"

    init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([Preset].self, from: data) {
            items = decoded
        } else {
            items = [
                Preset(id: 1, name: "Eau tiède", temp: 55, symbol: "drop"),
                Preset(id: 2, name: "Café", temp: 50, symbol: "cup.and.saucer"),
                Preset(id: 3, name: "Thé", temp: 55, symbol: "leaf")
            ]
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
}
