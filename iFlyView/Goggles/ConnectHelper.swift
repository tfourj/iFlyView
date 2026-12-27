import Combine
import CoreBluetooth
import Foundation
import NetworkExtension

/// Finds goggles nearby over Bluetooth, gets their Wi-Fi password and joins their network.
/// Call everything here from the main thread.
final class ConnectHelper: NSObject, ObservableObject {
    enum Step: Equatable {
        case idle
        /// Only shown if the search was asked for.
        case searching
        case found, connecting, needsApproval, waitingForWifi, joining
        /// iOS couldn't join, so the network is shown to join by hand.
        case manual(name: String, password: String)
        case failed(String)
    }

    @Published private(set) var step = Step.idle
    @Published private(set) var name = "DJI Goggles"
    /// Counts up when the phone has joined the goggles' network.
    @Published private(set) var joins = 0

    private static let service = CBUUID(string: "FFF0")
    private static let fromGoggles = CBUUID(string: "FFF4")
    private static let toGoggles = CBUUID(string: "FFF5")
    private static let phoneKey = "pairingID"

    private var central: CBCentralManager?
    private var goggles: CBPeripheral?
    private var input: CBCharacteristic?
    private var pairing: Pairing?
    private var timeout: Timer?
    private var questions: Timer?
    private var isSearching = false
    /// The network joined last, to go back to it without pairing. Only kept until the app quits.
    private var known: (goggles: UUID, network: String, password: String)?

    /// Bluetooth is only used, and its permission only asked for, once this is turned on.
    func setSearching(_ isOn: Bool) {
        guard isOn != isSearching else { return }
        isSearching = isOn
        if isOn {
            if central == nil { central = CBCentralManager(delegate: self, queue: .main) } else { scan() }
        } else {
            central?.stopScan()
            hangUp()
            goggles = nil
            step = .idle
        }
    }

    /// Looks for goggles again and shows it, also after the card was closed.
    func searchAgain() {
        guard isSearching, let central else { return }
        central.stopScan()
        hangUp()
        goggles = nil
        switch central.state {
        case .poweredOn: break
        case .unauthorized: return set(.failed("Allow Bluetooth in iOS Settings"))
        default: return set(.failed("Turn on Bluetooth"))
        }
        set(.searching)
        scan()
        expire(after: 20, "No goggles found")
    }

    func connect() {
        guard let central, central.state == .poweredOn, let goggles else { return searchAgain() }
        central.stopScan()
        hangUp()
        set(.connecting)
        pairing = Pairing(phone: Self.phone)
        goggles.delegate = self
        central.connect(goggles)
        expire(after: 15, "No answer from the goggles")
    }

    /// Hides the card until the next search.
    func dismiss() {
        central?.stopScan()
        hangUp()
        step = .idle
    }

    /// What the goggles know this phone by. Random, and kept so that they only ask once.
    private static var phone: String {
        if let id = UserDefaults.standard.string(forKey: phoneKey) { return id }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: phoneKey)
        return id
    }

    private func scan() {
        guard isSearching, step == .idle || step == .searching, let central, central.state == .poweredOn else { return }
        AppLog.write("Looking for goggles over Bluetooth")
        central.scanForPeripherals(withServices: nil)
    }

    private func set(_ new: Step) {
        guard step != new else { return }
        step = new
        switch new {
        case .manual: AppLog.write("Connect helper: join by hand")      // keeps the password out of the log
        default: AppLog.write("Connect helper: \(new)")
        }
    }

    private func fail(_ reason: String) {
        central?.stopScan()
        hangUp()
        set(.failed(reason))
    }

    private func hangUp() {
        timeout?.invalidate()
        questions?.invalidate()
        pairing = nil
        input = nil
        if let goggles, goggles.state != .disconnected { central?.cancelPeripheralConnection(goggles) }
    }

    private func expire(after seconds: Double, _ reason: String) {
        timeout?.invalidate()
        timeout = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            self?.fail(reason)
        }
    }

    // MARK: - Pairing

    private func send(_ frame: DumlFrame) {
        guard let goggles, let input else { return }
        let type: CBCharacteristicWriteType = input.properties.contains(.writeWithoutResponse)
            ? .withoutResponse : .withResponse
        let bytes = Data(frame.encoded())
        let size = max(20, goggles.maximumWriteValueLength(for: type))
        for start in stride(from: 0, to: bytes.count, by: size) {
            goggles.writeValue(bytes[start..<min(start + size, bytes.count)], for: input, type: type)
        }
    }

    private func handle(_ event: Pairing.Event) {
        switch event {
        case .needsApproval:
            set(.needsApproval)
            expire(after: 60, "Not confirmed in time")
        case .approved:
            set(.waitingForWifi)
            expire(after: 30, "The goggles' Wi-Fi is off")
            ask()
            questions?.invalidate()
            questions = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.ask() }
        case .refused: fail("The goggles declined")
        case .timedOut: fail("Not confirmed in time")
        case .finished(let name, let password): join(name, password)
        }
    }

    private func ask() {
        if let question = pairing?.question() { send(question) }
    }

    // MARK: - Wi-Fi

    private func join(_ network: String, _ password: String) {
        hangUp()
        set(.joining)
        let configuration = password.isEmpty
            ? NEHotspotConfiguration(ssid: network)
            : NEHotspotConfiguration(ssid: network, passphrase: password, isWEP: false)
        NEHotspotConfigurationManager.shared.apply(configuration) { [weak self] error in
            DispatchQueue.main.async { self?.joined(network, password, error as NSError?) }
        }
    }

    private func joined(_ network: String, _ password: String, _ error: NSError?) {
        guard step == .joining else { return }
        if let error, error.domain == NEHotspotConfigurationErrorDomain {
            switch NEHotspotConfigurationError(rawValue: error.code) {
            case .alreadyAssociated: break
            case .userDenied: return set(.found)
            default:
                AppLog.write("Can't join: \(error.localizedDescription)")
                return set(.manual(name: network, password: password))
            }
        } else if let error {
            AppLog.write("Can't join: \(error.localizedDescription)")
            return set(.manual(name: network, password: password))
        }
        if let goggles { known = (goggles.identifier, network, password) }
        joins += 1
        // iOS also reports success if the network was out of reach. The search ends once the link is up.
        expire(after: 20, "No live view on the goggles' Wi-Fi")
    }
}

// MARK: - Bluetooth

extension ConnectHelper: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: scan()
        case .unauthorized: AppLog.write("Bluetooth is not allowed")
        case .poweredOff:
            AppLog.write("Bluetooth is off")
            hangUp()
            step = .idle
        default: break
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi: NSNumber) {
        guard step == .idle || step == .searching else { return }
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name
        let maker = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        guard Self.isGoggles(maker.map { [UInt8]($0) } ?? [], name: localName) else { return }
        central.stopScan()
        timeout?.invalidate()
        goggles = peripheral
        name = localName ?? "DJI Goggles 3"
        // iOS may have left the goggles' Wi-Fi for one with internet.
        if let known, known.goggles == peripheral.identifier {
            AppLog.write("Going back to the goggles' Wi-Fi")
            self.known = nil      // if this fails, pair again
            join(known.network, known.password)
        } else {
            set(.found)
        }
    }

    /// DJI's maker ID, then the product. 0x51 is the Goggles 3.
    static func isGoggles(_ maker: [UInt8], name: String?) -> Bool {
        guard maker.count >= 3, maker[0] == 0xAA, maker[1] == 0x08 else { return false }
        return maker[2] == 0x51 || name?.localizedCaseInsensitiveContains("goggles") == true
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral === goggles, pairing != nil else { return }
        fail("Can't reach the goggles")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        guard peripheral === goggles, pairing != nil else { return }
        fail("The goggles disconnected")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else {
            return fail("Can't pair with these goggles")
        }
        peripheral.discoverCharacteristics([Self.fromGoggles, Self.toGoggles], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let found = service.characteristics ?? []
        guard let output = found.first(where: { $0.uuid == Self.fromGoggles }),
              let input = found.first(where: { $0.uuid == Self.toGoggles }) else {
            return fail("Can't pair with these goggles")
        }
        self.input = input
        peripheral.setNotifyValue(true, for: output)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard characteristic.isNotifying, let request = pairing?.request() else { return }
        send(request)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, let result = pairing?.receive([UInt8](data)) else { return }
        result.replies.forEach(send)
        result.events.forEach(handle)
    }
}
