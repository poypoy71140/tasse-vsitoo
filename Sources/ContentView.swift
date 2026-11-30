import SwiftUI

struct ContentView: View {
    @EnvironmentObject var cup: CupManager

    var body: some View {
        NavigationStack {
            if cup.connected && !cup.refreshing {
                MainView()
            } else {
                HomeView()
            }
        }
    }
}

// MARK: - Accueil : liste des tasses
struct HomeView: View {
    @EnvironmentObject var cup: CupManager
    @State private var showAdd = false
    @State private var showRename = false
    @State private var renameTarget: UUID?
    @State private var newName = ""

    var body: some View {
        List {
            if !cup.bluetoothReady {
                Section {
                    Text("Active le Bluetooth de l'iPhone et autorise l'app à l'utiliser.")
                }
            }

            Section("Mes tasses") {
                if cup.savedCups.isEmpty {
                    Text("Aucune tasse pour l'instant. Touche « Ajouter une tasse » pour commencer.")
                        .foregroundStyle(.secondary)
                }
                ForEach(cup.savedCups) { saved in
                    Button {
                        cup.connect(saved: saved)
                    } label: {
                        row(saved)
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            cup.remove(saved.id)
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                        Button {
                            startRename(saved)
                        } label: {
                            Label("Renommer", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                    .contextMenu {
                        Button {
                            startRename(saved)
                        } label: {
                            Label("Renommer", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            cup.remove(saved.id)
                        } label: {
                            Label("Supprimer", systemImage: "trash")
                        }
                    }
                }
            }

            if cup.refreshing {
                Section {
                    HStack {
                        ProgressView()
                        Text("Mise à jour des batteries…")
                        Spacer()
                        Button("Annuler") {
                            cup.cancelRefresh()
                        }
                    }
                }
            }

            if cup.connecting && !cup.refreshing {
                Section {
                    HStack {
                        ProgressView()
                        Text("Connexion à \(cup.cupName)…")
                        Spacer()
                        Button("Annuler") {
                            cup.disconnect()
                        }
                    }
                }
            }

            if !cup.statusMessage.isEmpty {
                Section {
                    Text(cup.statusMessage)
                        .foregroundStyle(.secondary)
                }
            }

            Section {
                Button {
                    showAdd = true
                } label: {
                    Label("Ajouter une tasse", systemImage: "plus")
                }
                .disabled(!cup.bluetoothReady)
            } footer: {
                Text("Pour te connecter : allume la tasse (appui long sur son bouton) et ferme l'app VSITOO. Glisse une tasse vers la gauche pour la renommer ou la supprimer.")
            }
        }
        .navigationTitle("Mes tasses")
        .refreshable {
            cup.refreshBatteries()
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    cup.refreshBatteries()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(cup.refreshing || cup.connecting || !cup.bluetoothReady || cup.savedCups.isEmpty)
            }
        }
        .sheet(isPresented: $showAdd) {
            AddCupView()
                .environmentObject(cup)
        }
        .alert("Renommer la tasse", isPresented: $showRename) {
            TextField("Nom", text: $newName)
            Button("Annuler", role: .cancel) { }
            Button("OK") {
                if let id = renameTarget {
                    cup.rename(id, to: newName)
                }
            }
        }
    }

    private func startRename(_ saved: SavedCup) {
        renameTarget = saved.id
        newName = saved.name
        showRename = true
    }

    private func row(_ saved: SavedCup) -> some View {
        HStack(spacing: 12) {
            MugView(color: saved.cupColor)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 3) {
                Text(saved.name)
                let details = [saved.model, saved.deviceName]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let level = saved.battery {
                    HStack(spacing: 4) {
                        Image(systemName: batterySymbolName(level, charging: saved.charging == true))
                            .foregroundStyle(saved.charging == true ? Color.green : Color.secondary)
                        Text("\(level) %" + (saved.charging == true ? " · en charge" : ""))
                        if let date = saved.batteryDate {
                            Text("· " + date.formatted(.relative(presentation: .named)))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                } else {
                    Text("Batterie inconnue")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if cup.currentID == saved.id && (cup.connecting || cup.refreshing) {
                ProgressView()
            } else {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Ajout d'une tasse (recherche Bluetooth)
struct AddCupView: View {
    @EnvironmentObject var cup: CupManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button(cup.scanning ? "Recherche en cours…" : "Relancer la recherche") {
                        cup.startScan()
                    }
                    .disabled(cup.scanning || !cup.bluetoothReady)
                } footer: {
                    Text("Allume la tasse (appui long sur son bouton), pose-la près de l'iPhone et ferme l'app VSITOO.")
                }

                if !cup.found.isEmpty {
                    Section("Tasses trouvées") {
                        ForEach(cup.found) { item in
                            Button {
                                cup.connect(to: item)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    MugView(color: CupColor.guess(from: item.name))
                                        .frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.name)
                                        if cup.savedCups.contains(where: { $0.id == item.id }) {
                                            Text("Déjà dans ta liste")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text("\(item.rssi) dBm")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if !cup.statusMessage.isEmpty {
                    Section {
                        Text(cup.statusMessage)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Ajouter une tasse")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fermer") {
                        cup.stopScan()
                        dismiss()
                    }
                }
            }
            .onAppear {
                cup.startScan()
            }
        }
    }
}

// MARK: - Écran principal
struct MainView: View {
    @EnvironmentObject var cup: CupManager
    @EnvironmentObject var presets: PresetStore
    @AppStorage("useFahrenheit") private var useFahrenheit = false

    @State private var wantedIndex: Double = 0
    @State private var dragging = false
    @State private var showSettings = false
    @State private var showPresetEditor = false

    private var options: [Double] {
        cup.targetOptions
    }

    private var wantedValue: Double {
        let index = min(max(Int(wantedIndex.rounded()), 0), options.count - 1)
        return options[index]
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if cup.emptyAlert {
                    Label("Tasse vide ! Verse ta boisson.", systemImage: "exclamationmark.triangle.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(.red, in: RoundedRectangle(cornerRadius: 16))
                }
                if !cup.statusMessage.isEmpty {
                    Text(cup.statusMessage)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                headerCard
                targetCard
                presetCards
            }
            .padding()
        }
        .navigationTitle(cup.cupName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    cup.disconnect()
                } label: {
                    Label("Mes tasses", systemImage: "chevron.left")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(cup)
        }
        .sheet(isPresented: $showPresetEditor) {
            PresetEditor()
                .environmentObject(presets)
        }
        .onAppear {
            syncSlider()
        }
        .onChange(of: cup.targetTemp) { _, _ in
            if !dragging {
                syncSlider()
            }
        }
        .onChange(of: cup.model) { _, _ in
            syncSlider()
        }
    }

    private func syncSlider() {
        wantedIndex = Double(cup.nearestIndex(to: cup.targetTemp))
    }

    // MARK: Affichage de la température (°C ou °F, réglage propre à l'app)
    private func format(_ celsius: Double?) -> String {
        guard let celsius else { return "—" }
        if useFahrenheit {
            let f = Int((celsius * 9.0 / 5.0 + 32.0).rounded())
            return "\(f) °F"
        }
        return "\(Int(celsius.rounded())) °C"
    }

    private var batterySymbol: String {
        batterySymbolName(cup.battery, charging: cup.charging)
    }

    // MARK: Cartes
    private var headerCard: some View {
        VStack(spacing: 10) {
            MugView(color: cup.cupColor)
                .frame(height: 80)
            Text(format(cup.currentTemp))
                .font(.system(size: 64, weight: .semibold, design: .rounded))
            Text(cup.heating ? "Chauffe vers \(format(cup.targetTemp))" : (cup.charging ? "Sur le chargeur" : "Éteinte"))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Image(systemName: batterySymbol)
                    .foregroundStyle(cup.charging ? Color.green : Color.secondary)
                Text((cup.battery.map { "\($0) %" } ?? "—") + (cup.charging ? " · en charge" : ""))
            }
            .foregroundStyle(.secondary)

            Button {
                if cup.heating {
                    cup.stop()
                } else {
                    cup.start(wantedValue)
                }
            } label: {
                Label(cup.heating ? "Arrêter" : "Lancer",
                      systemImage: cup.heating ? "stop.fill" : "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var targetCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Température cible")
                Spacer()
                Text(format(wantedValue))
                    .foregroundStyle(.secondary)
            }
            Slider(value: $wantedIndex,
                   in: 0...Double(max(options.count - 1, 1)),
                   step: 1,
                   onEditingChanged: { editing in
                dragging = editing
                if !editing && cup.heating {
                    cup.setTarget(wantedValue)
                }
            })
        }
        .padding()
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
    }

    private var presetCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Préréglages")
                    .font(.headline)
                Spacer()
                Button("Modifier") {
                    showPresetEditor = true
                }
            }
            ForEach(presets.items) { preset in
                Button {
                    wantedIndex = Double(cup.nearestIndex(to: Double(preset.temp)))
                    cup.start(Double(preset.temp))
                } label: {
                    HStack {
                        Image(systemName: preset.symbol)
                            .frame(width: 28)
                        VStack(alignment: .leading) {
                            Text(preset.name)
                            Text(format(Double(preset.temp)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding()
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
            }
        }
    }
}

// MARK: - Réglages de la tasse
struct SettingsView: View {
    @EnvironmentObject var cup: CupManager
    @Environment(\.dismiss) private var dismiss
    @AppStorage("useFahrenheit") private var useFahrenheit = false
    @AppStorage("autoStopEmpty") private var autoStopEmpty = true
    @State private var draftName = ""

    var body: some View {
        NavigationStack {
            Form {
                if cup.model?.supportsAutoSleep == true {
                    Section("Extinction automatique") {
                        Picker("Auto Sleep", selection: Binding(
                            get: { cup.autoSleepHours ?? 4 },
                            set: { cup.setAutoSleep($0) }
                        )) {
                            Text("2 heures").tag(2)
                            Text("4 heures").tag(4)
                        }
                        .pickerStyle(.segmented)
                    }
                }

                if cup.model?.supportsMusic == true {
                    Section("Music Mode") {
                        Picker("Mode", selection: Binding(
                            get: { cup.musicMode ?? -1 },
                            set: { cup.setMusic($0) }
                        )) {
                            Text("Désactivé").tag(-1)
                            ForEach(0..<6, id: \.self) { index in
                                Text("Mode \(index + 1)").tag(index)
                            }
                        }
                    }
                }

                if cup.model == .s6Plus {
                    Section {
                        Toggle("AI-Heat", isOn: Binding(
                            get: { cup.aiHeatOn },
                            set: { cup.setAIHeat($0) }
                        ))
                        if let seconds = cup.aiHeatSeconds {
                            let days = seconds / 86400
                            let hours = (seconds % 86400) / 3600
                            let minutes = (seconds % 3600) / 60
                            Text("Crédit restant dans la tasse : \(days) j \(hours) h \(minutes) min")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        Text("AI-Heat")
                    } footer: {
                        Text("La tasse chauffe toute seule dès que tu verses une boisson. Son temps d'utilisation est limité par un crédit enregistré dans la tasse (essai offert par VSITOO). Cette app le lit mais ne le renouvelle pas : quand il est épuisé, il faut passer par VSITOO.")
                    }
                    .onAppear { cup.readAIHeatCredit() }
                }

                if cup.model?.supportsNightLight == true {
                    Section("Night Light") {
                        Toggle("Allumer", isOn: Binding(
                            get: { cup.nightLightOn },
                            set: { cup.setNightLight($0) }
                        ))
                        HStack {
                            Text("Couleur")
                            Spacer()
                            Circle()
                                .fill(Color(hue: cup.nightHue / 360.0, saturation: 1, brightness: 1))
                                .frame(width: 24, height: 24)
                        }
                        Slider(
                            value: Binding(
                                get: { cup.nightHue },
                                set: { cup.setNightColor(hue: $0, brightness: cup.nightBrightness, final: false) }
                            ),
                            in: 0...359,
                            onEditingChanged: { editing in
                                if !editing {
                                    cup.setNightColor(hue: cup.nightHue, brightness: cup.nightBrightness, final: true)
                                }
                            }
                        )
                        Text("Luminosité : \(cup.nightBrightness)")
                        Slider(
                            value: Binding(
                                get: { Double(cup.nightBrightness) },
                                set: { cup.setNightColor(hue: cup.nightHue, brightness: Int($0.rounded()), final: false) }
                            ),
                            in: 5...50,
                            step: 1,
                            onEditingChanged: { editing in
                                if !editing {
                                    cup.setNightColor(hue: cup.nightHue, brightness: cup.nightBrightness, final: true)
                                }
                            }
                        )
                    }
                }

                if cup.model?.supportsEmptyProtection == true {
                    Section {
                        Toggle("Arrêt automatique si la tasse est vide", isOn: $autoStopEmpty)
                    } footer: {
                        Text("S6 Plus : l'app arrête la chauffe 3 secondes après l'alerte « tasse vide » de la tasse. S3 Pro : la tasse n'a pas d'alerte, l'app arrête la chauffe si la température monte de 3 °C en 15 secondes, ce qui arrive à vide (environ 35 secondes après le début) mais pas avec de l'eau. Si tu verses de l'eau très chaude pendant que la tasse chauffe, l'app peut l'arrêter par erreur : verse avant de lancer. Cette protection ne marche que quand l'app est ouverte et connectée.")
                    }
                }

                Section("Affichage") {
                    Toggle("Afficher en °F", isOn: $useFahrenheit)
                }

                Section("Tasse") {
                    TextField("Nom de la tasse", text: $draftName)
                        .onSubmit {
                            cup.renameCurrent(draftName)
                        }
                    Picker("Couleur de la tasse", selection: Binding(
                        get: { cup.cupColor },
                        set: { cup.setColor($0) }
                    )) {
                        ForEach(CupColor.allCases) { tint in
                            Text(tint.label).tag(tint)
                        }
                    }
                    LabeledContent("Modèle", value: cup.model?.rawValue ?? "—")
                    LabeledContent("Firmware", value: cup.firmware ?? "—")
                    LabeledContent("Hardware", value: cup.hardware ?? "—")
                }

                Section {
                    Button("Supprimer cette tasse de la liste", role: .destructive) {
                        cup.forgetCurrent()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Réglages")
            .onAppear {
                draftName = cup.cupName
            }
            .onDisappear {
                cup.renameCurrent(draftName)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Édition des préréglages
struct PresetEditor: View {
    @EnvironmentObject var presets: PresetStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ForEach($presets.items) { $preset in
                    Section("Préréglage \(preset.id)") {
                        TextField("Nom", text: $preset.name)
                        Stepper("Température : \(preset.temp) °C",
                                value: $preset.temp, in: 30...66, step: 1)
                    }
                }
            }
            .navigationTitle("Préréglages")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { dismiss() }
                }
            }
        }
    }
}
