import Foundation
import CoreBluetooth

/// Une tasse enregistrée dans l'app (le nom est propre à l'app, la tasse ne le connaît pas).
struct SavedCup: Identifiable, Codable, Equatable {
    let id: UUID          // identifiant Bluetooth de la tasse sur cet iPhone
    var name: String      // nom choisi par l'utilisateur
    var deviceName: String // nom Bluetooth d'origine, ex. Hi-S3_PRO-…
}

/// Gère la connexion Bluetooth avec les tasses VSITOO (testé sur S3 Pro).
///
/// Protocole décodé à partir des captures de l'app officielle :
/// - service A300, caractéristique A301 = commandes (écriture sans réponse),
///   caractéristique A302 = notifications
/// - 03     -> demande l'état ; réponse 03 01 [état] [temp] [batterie] [cible] 00 02 [autosleep h]
/// - 04     -> demande les infos ; réponse 04 01 [fw x.y.z] [hw x.y.z]
/// - 02 XX  -> lance / règle la cible à XX °C (30 à 65) ; 02 00 -> arrête ; accusé 02 01
/// - 08 HH  -> Auto Sleep en heures (2 ou 4) ; accusé 08 01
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

    // MARK: - État affiché
    @Published var bluetoothReady = false
    @Published var scanning = false
    @Published var connecting = false
    @Published var connected = false
    @Published var found: [Found] = []
    @Published var statusMessage = ""

    @Published var heating = false
    @Published var currentTemp: Int? = nil
    @Published var battery: Int? = nil
    @Published var targetTemp: Int = 45
    @Published var autoSleepHours: Int? = nil
    @Published var firmware: String? = nil
    @Published var hardware: String? = nil

    // MARK: - Bluetooth
    private let serviceUUID = CBUUID(string: "A300")
    private let commandUUID = CBUUID(string: "A301")
    private let notifyUUID = CBUUID(string: "A302")
    private let cupsKey = "savedCups.v1"

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var commandChar: CBCharacteristic?
    private var notifyChar: CBCharacteristic?
    private var pollTimer: Timer?
    private var pendingDeviceName: String?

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
        heating = false
        currentTemp = nil
        battery = nil
        autoSleepHours = nil
        firmware = nil
        hardware = nil
    }

    // MARK: - Commandes
    func start(_ temperature: Int) {
        let t = min(65, max(30, temperature))
        targetTemp = t
        send([0x02, UInt8(t)], thenRefresh: true)
    }

    func setTarget(_ temperature: Int) {
        start(temperature)
    }

    func stop() {
        send([0x02, 0x00], thenRefresh: true)
    }

    func setAutoSleep(_ hours: Int) {
        guard hours == 2 || hours == 4 else { return }
        autoSleepHours = hours
        send([0x08, UInt8(hours)], thenRefresh: true)
    }

    private func requestState() {
        send([0x03], thenRefresh: false)
    }

    private func send(_ bytes: [UInt8], thenRefresh: Bool) {
        guard let p = peripheral, let c = commandChar else { return }
        p.writeValue(Data(bytes), for: c, type: .withoutResponse)
        if thenRefresh {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.requestState()
            }
        }
    }

    private func startPolling() {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.requestState()
        }
    }

    // MARK: - CBCentralManagerDelegate
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        bluetoothReady = (central.state == .poweredOn)
        if central.state != .poweredOn {
            peripheral = nil
            resetState()
            statusMessage = "Le Bluetooth de l'iPhone est désactivé ou non autorisé."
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
        peripheral.discoverServices([serviceUUID])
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
        for service in services where service.uuid == serviceUUID {
            peripheral.discoverCharacteristics([commandUUID, notifyUUID], for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService,
                    error: Error?) {
        guard let chars = service.characteristics else { return }
        for c in chars {
            if c.uuid == commandUUID { commandChar = c }
            if c.uuid == notifyUUID { notifyChar = c }
        }
        if let n = notifyChar, commandChar != nil {
            peripheral.setNotifyValue(true, for: n)
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil, characteristic.uuid == notifyUUID, characteristic.isNotifying else { return }
        connecting = false
        connected = true
        statusMessage = ""
        send([0x03], thenRefresh: false)
        send([0x04], thenRefresh: false)
        startPolling()
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic.uuid == notifyUUID, let data = characteristic.value else { return }
        parse([UInt8](data))
    }

    // MARK: - Décodage des trames
    private func parse(_ b: [UInt8]) {
        guard let first = b.first else { return }
        switch first {
        case 0x03 where b.count >= 9:
            heating = (b[2] == 2)
            currentTemp = Int(b[3])
            battery = Int(b[4])
            if b[5] > 0 { targetTemp = Int(b[5]) }
            autoSleepHours = Int(b[8])
        case 0x04 where b.count >= 8:
            firmware = "\(b[2]).\(b[3]).\(b[4])"
            hardware = "\(b[5]).\(b[6]).\(b[7])"
        default:
            break // accusés de réception (02 01, 07 01, 08 01) : rien à faire
        }
    }
}
