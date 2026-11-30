import Foundation
import CoreBluetooth

/// Modèles de tasses pris en charge. Chaque modèle a son propre protocole,
/// décodé à partir de captures Bluetooth de l'app VSITOO d'origine.
enum CupModel: String, Codable {
    case s3Pro = "S3 Pro"
    case s6Plus = "S6 Plus"

    var serviceUUID: CBUUID {
        switch self {
        case .s3Pro: return CBUUID(string: "A300")
        case .s6Plus: return CBUUID(string: "A3000000-0000-0000-0000-000000000000")
        }
    }
    var commandUUID: CBUUID {
        switch self {
        case .s3Pro: return CBUUID(string: "A301")
        case .s6Plus: return CBUUID(string: "A3010000-0000-0000-0000-000000000000")
        }
    }
    var notifyUUID: CBUUID {
        switch self {
        case .s3Pro: return CBUUID(string: "A302")
        case .s6Plus: return CBUUID(string: "A3020000-0000-0000-0000-000000000000")
        }
    }

    /// Délai entre deux demandes d'état (l'app d'origine interroge la S3 Pro toutes les 5 s ;
    /// ici 2 s pour repérer plus vite une chauffe à vide).
    var pollInterval: TimeInterval {
        switch self {
        case .s3Pro: return 2
        case .s6Plus: return 1
        }
    }

    var supportsAutoSleep: Bool { self == .s3Pro }
    var supportsMusic: Bool { self == .s6Plus }
    var supportsNightLight: Bool { self == .s6Plus }
    /// S6 Plus : alerte de la tasse. S3 Pro : estimation par la vitesse de montée de la température.
    var supportsEmptyProtection: Bool { true }

    /// Températures cibles possibles, en °C.
    /// S3 Pro : 30 à 65 °C par pas de 5.
    /// S6 Plus : 16 valeurs de 120 à 150 °F par pas de 2 °F, converties en °C
    /// (48,89 ; 50 ; 51,11 ; … ; 65,56), affichées arrondies : 49 à 66 °C.
    var targetOptions: [Double] {
        switch self {
        case .s3Pro:
            return stride(from: 30.0, through: 65.0, by: 5.0).map { $0 }
        case .s6Plus:
            return (-1...14).map { 50.0 + Double($0) * 10.0 / 9.0 }
        }
    }
}

/// Une tasse enregistrée dans l'app (le nom est propre à l'app, la tasse ne le connaît pas).
struct SavedCup: Identifiable, Codable, Equatable {
    let id: UUID           // identifiant Bluetooth de la tasse sur cet iPhone
    var name: String       // nom choisi par l'utilisateur
    var deviceName: String // nom Bluetooth d'origine, ex. Hi-S3_PRO-… ou S6-PLUS-…
    var model: String? = nil // modèle détecté à la connexion
    var color: String? = nil // couleur choisie (CupColor), sinon déduite du nom
    var battery: Int? = nil  // dernier niveau de batterie connu, en %
    var batteryDate: Date? = nil // moment de ce relevé
    var charging: Bool? = nil // la tasse était sur son chargeur lors de ce relevé

    var cupColor: CupColor {
        CupColor(rawValue: color ?? "") ?? CupColor.guess(from: deviceName)
    }
}

/// Gère la connexion Bluetooth avec les tasses VSITOO.
///
/// S3 Pro (service A300, commandes sur A301, notifications sur A302) :
/// - 03 -> état : 03 01 [état] [temp] [batterie] [cible] 00 02 [autosleep h]
/// - 04 -> infos : 04 01 [fw x.y.z] [hw x.y.z]
/// - 02 XX -> lance / règle XX °C ; 02 00 -> arrête ; 08 HH -> Auto Sleep (2 ou 4 h)
///
/// S6 Plus (service A3000000-…, commandes sur A3010000-…, notifications sur A3020000-…) :
/// - 03 -> état sur 21 octets : [2] état (0 arrêt, 1 marche, 5 alerte tasse vide,
///   9 chauffe coupée par la tasse après l'alerte), [3].[4] température actuelle
///   (entier, centièmes), [5].[6] cible (idem), [8..10] couleur du Night Light (RGB),
///   [11] mode musique (0 à 5, 0x16 = aucun), [12] batterie, [20] Night Light allumé
/// - 02 -> infos ; 06 01 -> lance ; 06 00 -> arrête ; 04 XX YY -> règle la cible
/// - 09 mm -> mode musique ; 09 16 -> coupe la musique
/// - 07 R G B 01 -> Night Light allumé avec cette couleur (luminosité 5 à 50 :
///   canal maximal = luminosité × 5,1) ; 07 R G B 00 -> Night Light éteint
/// - AI-Heat : commande pas encore identifiée
final class CupManager: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {

    struct Found: Identifiable {
        let id: UUID
        let name: String
        var rssi: Int
        let peripheral: CBPeripheral
    }

    // MARK: - Tasses enregistrées
    @Published var savedCups: [SavedCup] = [] {
        didSet { saveCups() }
    }
    /// Tasse en cours de connexion ou connectée.
    @Published var currentID: UUID? = nil

    var cupName: String {
        savedCups.first(where: { $0.id == currentID })?.name ?? "Tasse"
    }

    var cupColor: CupColor {
        savedCups.first(where: { $0.id == currentID })?.cupColor ?? .noir
    }

    func setColor(_ newColor: CupColor) {
        if let index = savedCups.firstIndex(where: { $0.id == currentID }) {
            savedCups[index].color = newColor.rawValue
        }
    }

    // MARK: - État affiché
    @Published var bluetoothReady = false
    @Published var scanning = false
    @Published var connecting = false
    @Published var connected = false
    @Published var found: [Found] = []
    @Published var refreshing = false
    @Published var statusMessage = ""

    @Published var model: CupModel? = nil
    @Published var heating = false
    @Published var emptyAlert = false
    @Published var currentTemp: Double? = nil
    @Published var battery: Int? = nil
    /// true quand la tasse est posée sur son chargeur (S3 Pro : octet d état = 1 ; S6 Plus : bit 0x10)
    @Published var charging = false
    @Published var targetTemp: Double = 45
    @Published var autoSleepHours: Int? = nil
    /// -1 = aucune musique, 0 à 5 = modes 1 à 6 (S6 Plus)
    @Published var musicMode: Int? = nil
    @Published var nightLightOn = false
    /// AI-Heat (S6 Plus) : la tasse chauffe toute seule dès qu'il y a un liquide. Non lisible dans l'état, donc mémorisé ici.
    @Published var aiHeatOn = false
    /// Crédit AI-Heat restant dans la tasse, en secondes (réponse à la commande 20)
    @Published var aiHeatSeconds: Int? = nil
    @Published var nightHue: Double = 40       // 0 à 359 degrés
    @Published var nightBrightness: Int = 35   // 5 à 50
    @Published var firmware: String? = nil
    @Published var hardware: String? = nil

    var targetOptions: [Double] {
        (model ?? .s3Pro).targetOptions
    }

    func nearestIndex(to value: Double) -> Int {
        let options = targetOptions
        var best = 0
        var bestGap = Double.greatestFiniteMagnitude
        for (index, option) in options.enumerated() {
            let gap = abs(option - value)
            if gap < bestGap {
                bestGap = gap
                best = index
            }
        }
        return best
    }

    /// Arrêt automatique de sécurité quand la S6 Plus signale « tasse vide ».
    var autoStopWhenEmpty: Bool {
        UserDefaults.standard.object(forKey: "autoStopEmpty") as? Bool ?? true
    }

    // MARK: - Bluetooth
    private let cupsKey = "savedCups.v1"

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var commandChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var pollTimer: Timer?
    private var pendingDeviceName: String?
    private var emptySince: Date?
    private var autoStopSent = false
    private var nightSynced = false
    private var s3History: [(date: Date, temp: Double)] = []
    private var didAutoRefresh = false
    private var refreshQueue: [UUID] = []
    private var refreshTimeout: DispatchWorkItem?
    private var refreshStepDone = false
    private var lastNightSend = Date.distantPast

    override init() {
        super.init()
        loadCups()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - Enregistrement des tasses
    private func loadCups() {
        if let data = UserDefaults.standard.data(forKey: cupsKey),
           let decoded = try? JSONDecoder().decode([SavedCup].self, from: data) {
            savedCups = decoded
        }
        // Reprise de la tasse enregistrée par la première version de l'app
        if savedCups.isEmpty,
           let old = UserDefaults.standard.string(forKey: "lastCupIdentifier"),
           let id = UUID(uuidString: old) {
            savedCups = [SavedCup(id: id, name: "Ma tasse", deviceName: "")]
        }
        UserDefaults.standard.removeObject(forKey: "lastCupIdentifier")
    }

    private func saveCups() {
        if let data = try? JSONEncoder().encode(savedCups) {
            UserDefaults.standard.set(data, forKey: cupsKey)
        }
    }

    func rename(_ id: UUID, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = savedCups.firstIndex(where: { $0.id == id }) else { return }
        savedCups[index].name = trimmed
    }

    func renameCurrent(_ newName: String) {
        if let id = currentID {
            rename(id, to: newName)
        }
    }

    func remove(_ id: UUID) {
        if currentID == id {
            disconnect()
        }
        savedCups.removeAll { $0.id == id }
    }

    func forgetCurrent() {
        if let id = currentID {
            remove(id)
        }
    }

    private func remember(_ p: CBPeripheral) {
        let device = pendingDeviceName ?? p.name ?? ""
        if let index = savedCups.firstIndex(where: { $0.id == p.identifier }) {
            if savedCups[index].deviceName.isEmpty && !device.isEmpty {
                savedCups[index].deviceName = device
            }
        } else {
            savedCups.append(SavedCup(id: p.identifier,
                                      name: "Tasse \(savedCups.count + 1)",
                                      deviceName: device))
        }
        currentID = p.identifier
    }

    private func rememberModel(_ model: CupModel) {
        if let index = savedCups.firstIndex(where: { $0.id == currentID }) {
            savedCups[index].model = model.rawValue
        }
    }

    // MARK: - Recherche et connexion
    func startScan() {
        guard central.state == .poweredOn else { return }
        found = []
        statusMessage = ""
        scanning = true
        central.scanForPeripherals(withServices: nil, options: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in
            self?.stopScan()
        }
    }

    func stopScan() {
        guard scanning else { return }
        central.stopScan()
        scanning = false
        if found.isEmpty {
            statusMessage = "Aucune tasse trouvée. Vérifie qu'elle est allumée, proche, et que l'app VSITOO est fermée."
        }
    }

    /// Connexion à une tasse déjà enregistrée.
    func connect(saved: SavedCup) {
        guard central.state == .poweredOn else { return }
        cancelRefresh()
        stopScan()
        if peripheral != nil { disconnect() }
        guard let p = central.retrievePeripherals(withIdentifiers: [saved.id]).first else {
            statusMessage = "Tasse introuvable. Utilise « Ajouter une tasse » pour la retrouver."
            return
        }
        pendingDeviceName = nil
        currentID = saved.id
        open(p)
    }

    /// Connexion à une tasse trouvée par la recherche (elle sera enregistrée).
    func connect(to item: Found) {
        cancelRefresh()
        stopScan()
        if peripheral != nil { disconnect() }
        pendingDeviceName = item.name
        currentID = item.id
        open(item.peripheral)
    }

    private func open(_ p: CBPeripheral) {
        peripheral = p
        p.delegate = self
        connecting = true
        statusMessage = ""
        central.connect(p, options: nil)
    }

    /// Déconnexion volontaire (la tasse reste enregistrée).
    func disconnect() {
        pollTimer?.invalidate()
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
        peripheral = nil
        resetState()
    }

    private func resetState() {
        pollTimer?.invalidate()
        pollTimer = nil
        connected = false
        connecting = false
        currentID = nil
        commandChar = nil
        notifyChar = nil
        model = nil
        heating = false
        emptyAlert = false
        currentTemp = nil
        battery = nil
        charging = false
        autoSleepHours = nil
        musicMode = nil
        nightLightOn = false
        aiHeatOn = false
        aiHeatSeconds = nil
        nightSynced = false
        s3History.removeAll()
        firmware = nil
        hardware = nil
        emptySince = nil
        autoStopSent = false
    }

    // MARK: - Commandes
    /// Lance la chauffe à la température demandée (arrondie à la valeur permise la plus proche).
    func start(_ temperature: Double) {
        guard let model = model else { return }
        let option = targetOptions[nearestIndex(to: temperature)]
        targetTemp = option
        emptyAlert = false
        s3History.removeAll()
        switch model {
        case .s3Pro:
            sendSequence([[0x02, UInt8(Int(option.rounded()))]])
        case .s6Plus:
            var commands = [encodeS6Target(option), [0x06, 0x01]]
            if nightLightOn {
                // L'app d'origine éteint le Night Light quand la chauffe démarre.
                commands.append(nightCommand(on: false))
                nightLightOn = false
            }
            sendSequence(commands)
        }
    }

    /// Change la cible pendant que la tasse chauffe.
    func setTarget(_ temperature: Double) {
        guard let model = model else { return }
        let option = targetOptions[nearestIndex(to: temperature)]
        targetTemp = option
        switch model {
        case .s3Pro:
            sendSequence([[0x02, UInt8(Int(option.rounded()))]])
        case .s6Plus:
            sendSequence([encodeS6Target(option)])
        }
    }

    func stop() {
        guard let model = model else { return }
        switch model {
        case .s3Pro: sendSequence([[0x02, 0x00]])
        case .s6Plus:
            // L'app d'origine coupe toujours l'AI-Heat (17 00) avant l'arrêt : sans cela la tasse
            // reste en mode automatique et repart seule quand il y a un liquide.
            aiHeatOn = false
            sendSequence([[0x17, 0x00], [0x06, 0x00]])
        }
    }

    /// Active ou coupe l'AI-Heat (S6 Plus). Ne modifie pas le crédit de la tasse.
    func setAIHeat(_ on: Bool) {
        guard model == .s6Plus else { return }
        aiHeatOn = on
        emptyAlert = false
        if on {
            sendSequence([[0x17, 0x01], [0x06, 0x01], [0x20]])
        } else {
            sendSequence([[0x17, 0x00], [0x06, 0x00], [0x20]])
        }
    }

    /// Relit le crédit AI-Heat restant (S6 Plus).
    func readAIHeatCredit() {
        guard model == .s6Plus else { return }
        send([0x20])
    }

    func setAutoSleep(_ hours: Int) {
        guard model == .s3Pro, hours == 2 || hours == 4 else { return }
        autoSleepHours = hours
        sendSequence([[0x08, UInt8(hours)]])
    }

    /// -1 = couper la musique, 0 à 5 = modes 1 à 6.
    func setMusic(_ mode: Int) {
        guard model == .s6Plus else { return }
        musicMode = mode
        sendSequence([[0x09, mode < 0 ? 0x16 : UInt8(min(mode, 5))]])
    }

    func setNightLight(_ on: Bool) {
        guard model == .s6Plus else { return }
        nightLightOn = on
        var commands = [nightCommand(on: on)]
        if on {
            // L'app d'origine coupe aussi la musique quand le Night Light s'allume.
            commands.append([0x09, 0x16])
            musicMode = -1
        }
        sendSequence(commands)
    }

    /// Couleur (teinte 0 à 359) et luminosité (5 à 50) du Night Light.
    func setNightColor(hue: Double, brightness: Int, final: Bool) {
        guard model == .s6Plus else { return }
        nightHue = min(359, max(0, hue))
        nightBrightness = min(50, max(5, brightness))
        guard nightLightOn else { return }
        let now = Date()
        if final || now.timeIntervalSince(lastNightSend) >= 0.2 {
            lastNightSend = now
            send(nightCommand(on: true))
        }
    }

    private func nightCommand(on: Bool) -> [UInt8] {
        return [0x07] + nightRGB() + [on ? 0x01 : 0x00]
    }

    /// Couleur pleine saturation dont le canal maximal vaut luminosité × 5,1
    /// (luminosité 35 -> 179, luminosité 50 -> 255, luminosité 5 -> 26).
    private func nightRGB() -> [UInt8] {
        let value = Double(nightBrightness) / 50.0
        let h = min(359.999, max(0, nightHue))
        let x = value * (1 - abs((h / 60).truncatingRemainder(dividingBy: 2) - 1))
        var r = 0.0, g = 0.0, b = 0.0
        switch h {
        case 0..<60: r = value; g = x
        case 60..<120: r = x; g = value
        case 120..<180: g = value; b = x
        case 180..<240: g = x; b = value
        case 240..<300: r = x; b = value
        default: r = value; b = x
        }
        func byte(_ component: Double) -> UInt8 {
            return UInt8(min(255, max(0, Int((component * 255).rounded()))))
        }
        return [byte(r), byte(g), byte(b)]
    }

    private func hue(r: Double, g: Double, b: Double) -> Double {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let d = maxC - minC
        guard d > 0 else { return 0 }
        var h: Double
        if maxC == r {
            h = 60 * ((g - b) / d).truncatingRemainder(dividingBy: 6)
        } else if maxC == g {
            h = 60 * (((b - r) / d) + 2)
        } else {
            h = 60 * (((r - g) / d) + 4)
        }
        if h < 0 { h += 360 }
        return min(359, h)
    }

    /// Température S6 Plus : partie entière puis centièmes (ex. 55,56 -> 0x37 0x38).
    private func encodeS6Target(_ value: Double) -> [UInt8] {
        var whole = Int((value + 0.0001).rounded(.down))
        var hundredths = Int(((value - Double(whole)) * 100).rounded())
        if hundredths >= 100 {
            whole += 1
            hundredths = 0
        }
        if hundredths < 0 { hundredths = 0 }
        return [0x04, UInt8(whole), UInt8(hundredths)]
    }

    private func requestState() {
        send([0x03])
    }

    private func send(_ bytes: [UInt8]) {
        guard let p = peripheral, let c = commandChar else { return }
        p.writeValue(Data(bytes), for: c, type: .withoutResponse)
    }

    /// Envoie des commandes espacées de 0,15 s, puis redemande l'état.
    private func sendSequence(_ commands: [[UInt8]]) {
        var delay = 0.0
        for command in commands {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.send(command)
            }
            delay += 0.15
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.15) { [weak self] in
            self?.requestState()
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        let interval = model?.pollInterval ?? 5
        pollTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.requestState()
        }
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothReady = (central.state == .poweredOn)
        if central.state != .poweredOn {
            peripheral = nil
            cancelRefresh()
            resetState()
            statusMessage = "Le Bluetooth de l'iPhone est désactivé ou non autorisé."
        } else if !didAutoRefresh && !savedCups.isEmpty {
            didAutoRefresh = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.refreshBatteries()
            }
        }
    }

    func centralManager(_ central: CBCentralManager,
                        didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? ""
        let lower = name.lowercased()
        guard lower.hasPrefix("hi-") || lower.contains("s3") || lower.contains("s6") || lower.contains("vsitoo") else {
            return
        }
        let item = Found(id: peripheral.identifier, name: name, rssi: RSSI.intValue, peripheral: peripheral)
        if let index = found.firstIndex(where: { $0.id == item.id }) {
            found[index] = item
        } else {
            found.append(item)
        }
        found.sort { $0.rssi > $1.rssi }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral?.identifier == peripheral.identifier else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        remember(peripheral)
        peripheral.discoverServices([CupModel.s3Pro.serviceUUID, CupModel.s6Plus.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        self.peripheral = nil
        resetState()
        statusMessage = "Connexion impossible. Ferme l'app VSITOO et réessaie."
    }

    func centralManager(_ central: CBCentralManager,
                        didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard self.peripheral?.identifier == peripheral.identifier else { return }
        let unexpected = connected
        self.peripheral = nil
        resetState()
        if unexpected {
            statusMessage = "Tasse déconnectée."
        }
    }

    // MARK: - CBPeripheralDelegate
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for candidate in [CupModel.s3Pro, CupModel.s6Plus] {
            if let service = services.first(where: { $0.uuid == candidate.serviceUUID }) {
                model = candidate
                peripheral.discoverCharacteristics([candidate.commandUUID, candidate.notifyUUID],
                                                   for: service)
                return
            }
        }
        statusMessage = "Cette tasse n'est pas prise en charge (services Bluetooth inconnus)."
        disconnect()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard let model = model, let chars = service.characteristics else { return }
        for c in chars {
            if c.uuid == model.commandUUID { commandChar = c }
            if c.uuid == model.notifyUUID { notifyChar = c }
        }
        if let n = notifyChar, commandChar != nil {
            rememberModel(model)
            peripheral.setNotifyValue(true, for: n)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil, let model = model,
              characteristic.uuid == model.notifyUUID, characteristic.isNotifying else { return }
        connecting = false
        connected = true
        statusMessage = ""
        send([0x03])
        switch model {
        case .s3Pro: send([0x04]) // infos de la tasse
        case .s6Plus: send([0x02]) // infos de la tasse
        }
        startPolling()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard let model = model,
              characteristic.uuid == model.notifyUUID,
              let data = characteristic.value else { return }
        switch model {
        case .s3Pro: parseS3([UInt8](data))
        case .s6Plus: parseS6([UInt8](data))
        }
    }

    // MARK: - Décodage des trames
    private func parseS3(_ b: [UInt8]) {
        guard let first = b.first else { return }
        switch first {
        case 0x03 where b.count >= 9:
            heating = (b[2] == 2)
            charging = (b[2] == 1)
            currentTemp = Double(b[3])
            battery = Int(b[4])
            if b[5] > 0 { targetTemp = Double(b[5]) }
            autoSleepHours = Int(b[8])
            checkS3DryHeating()
            recordBattery()
        case 0x04 where b.count >= 8:
            firmware = "\(b[2]).\(b[3]).\(b[4])"
            hardware = "\(b[5]).\(b[6]).\(b[7])"
        default:
            break // accusés de réception (02 01, 08 01) : rien à faire
        }
    }

    private func parseS6(_ b: [UInt8]) {
        guard let first = b.first else { return }
        switch first {
        case 0x03 where b.count >= 21:
            // Octet 2 : quatre bits de poids faible = état (0, 1, 5, 9), bit 0x10 = sur le chargeur.
            let state = b[2] & 0x0F
            charging = (b[2] & 0x10) != 0
            heating = (state == 1 || state == 5 || state == 9)
            currentTemp = Double(b[3]) + Double(b[4]) / 100.0
            targetTemp = Double(b[5]) + Double(b[6]) / 100.0
            musicMode = (b[11] <= 5) ? Int(b[11]) : -1
            battery = Int(b[12])
            nightLightOn = (b[20] == 1)
            if !nightSynced {
                // Une seule fois par connexion : reprend la couleur enregistrée dans la tasse.
                nightSynced = true
                let maxC = Double(max(b[8], b[9], b[10]))
                if maxC > 0 {
                    nightBrightness = min(50, max(5, Int((maxC / 255.0 * 50.0).rounded())))
                    nightHue = hue(r: Double(b[8]), g: Double(b[9]), b: Double(b[10]))
                }
            }
            handleEmpty(state == 5 || state == 9)
            recordBattery()
        case 0x02 where b.count >= 8:
            firmware = "\(b[2]).\(b[3]).\(b[4])"
            hardware = "\(b[5]).\(b[6]).\(b[7])"
        case 0x20 where b.count >= 8:
            // 20 01 00 00 00 HH MM SS : crédit AI-Heat restant en secondes (3 derniers octets)
            aiHeatSeconds = Int(b[5]) << 16 | Int(b[6]) << 8 | Int(b[7])
        default:
            break // accusés de réception (06 01, 04 01, 09 01, 07 01, 17 01) : rien à faire
        }
    }

    /// S3 Pro : pas d'alerte « tasse vide » dans la tasse, donc estimation par la température.
    /// Mesures : avec 250 ml d'eau froide la température n'a pas bougé en 60 s ; à vide elle monte
    /// de 1 °C toutes les 4 à 5 s après une quinzaine de secondes. Une hausse de 3 °C en 15 s
    /// déclenche l'arrêt (environ 35 s après le début d'une chauffe à vide).
    private func checkS3DryHeating() {
        guard heating, let temp = currentTemp else {
            s3History.removeAll()
            return
        }
        let now = Date()
        s3History.append((date: now, temp: temp))
        s3History.removeAll { now.timeIntervalSince($0.date) > 15 }
        guard autoStopWhenEmpty,
              let lowest = s3History.map({ $0.temp }).min() else { return }
        if temp - lowest >= 3 {
            s3History.removeAll()
            emptyAlert = true
            statusMessage = "Montée de température anormale : la tasse est probablement vide. Chauffe arrêtée automatiquement."
            stop()
        }
    }

    // MARK: - Niveau de batterie de chaque tasse
    /// Mémorise le niveau de batterie de la tasse connectée (au plus une fois par minute si inchangé).
    private func recordBattery() {
        guard let level = battery,
              let index = savedCups.firstIndex(where: { $0.id == currentID }) else { return }
        let old = savedCups[index]
        if old.battery != level || Date().timeIntervalSince(old.batteryDate ?? .distantPast) > 60 {
            savedCups[index].battery = level
            savedCups[index].batteryDate = Date()
        }
        if old.charging != charging {
            savedCups[index].charging = charging
        }
        // Pendant l'actualisation : un relevé suffit, on passe à la tasse suivante.
        if refreshing && !refreshStepDone {
            refreshStepDone = true
            refreshTimeout?.cancel()
            disconnect()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.nextRefresh()
            }
        }
    }

    /// Se connecte une à une aux tasses enregistrées pour relever leur batterie.
    func refreshBatteries() {
        guard bluetoothReady, !refreshing, !connected, !connecting, !savedCups.isEmpty else { return }
        stopScan()
        refreshQueue = savedCups.map { $0.id }
        refreshing = true
        statusMessage = ""
        nextRefresh()
    }

    func cancelRefresh() {
        guard refreshing else { return }
        refreshing = false
        refreshQueue = []
        refreshTimeout?.cancel()
        if peripheral != nil {
            disconnect()
        }
    }

    private func nextRefresh() {
        refreshTimeout?.cancel()
        guard refreshing else { return }
        guard !refreshQueue.isEmpty else {
            refreshing = false
            return
        }
        let id = refreshQueue.removeFirst()
        guard let p = central.retrievePeripherals(withIdentifiers: [id]).first else {
            nextRefresh()
            return
        }
        refreshStepDone = false
        pendingDeviceName = nil
        currentID = id
        open(p)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.refreshing, !self.refreshStepDone else { return }
            self.refreshStepDone = true
            self.disconnect()   // tasse éteinte ou hors de portée : on passe à la suivante
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.nextRefresh()
            }
        }
        refreshTimeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: work)
    }

    /// Alerte « tasse vide » et arrêt automatique de sécurité (S6 Plus, états 5 et 9).
    private func handleEmpty(_ empty: Bool) {
        emptyAlert = empty
        guard empty else {
            emptySince = nil
            autoStopSent = false
            return
        }
        // En AI-Heat, l'alerte veut seulement dire « verse ta boisson » : la tasse repart seule.
        guard autoStopWhenEmpty, !aiHeatOn else { return }
        if emptySince == nil {
            emptySince = Date()
        } else if !autoStopSent,
                  let since = emptySince,
                  Date().timeIntervalSince(since) >= 3 {
            autoStopSent = true
            statusMessage = "Tasse vide : la chauffe a été arrêtée automatiquement."
            stop()
        }
    }
}
