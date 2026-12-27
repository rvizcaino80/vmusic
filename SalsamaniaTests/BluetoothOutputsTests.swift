import XCTest
@testable import Salsamania

/// Emparejar los dispositivos Bluetooth con las salidas de audio, sin tocar el Bluetooth del Mac.
final class BluetoothOutputsTests: XCTestCase {
    private let speaker = PairedAudioDevice(address: "aabbccddeeff", name: "Altavoz")
    private let headphones = PairedAudioDevice(address: "112233445566", name: "Audífonos")

    func testMatchesAudioIdentifierWithAddress() {
        XCTAssertTrue(BluetoothOutputs.matches(uid: "AA-BB-CC-DD-EE-FF:output", address: "aa-bb-cc-dd-ee-ff"))
        XCTAssertTrue(BluetoothOutputs.matches(uid: "AA-BB-CC-DD-EE-FF:input", address: "aabbccddeeff"))
        XCTAssertFalse(BluetoothOutputs.matches(uid: "AA-BB-CC-DD-EE-00:output", address: "aabbccddeeff"))
        XCTAssertFalse(BluetoothOutputs.matches(uid: "BuiltInSpeakerDevice", address: "aabbccddeeff"))
        XCTAssertFalse(BluetoothOutputs.matches(uid: "", address: ""))
    }

    func testRepeatedDevicesAppearOnce() {
        XCTAssertEqual(BluetoothOutputs.unique([headphones, speaker, speaker]), [speaker, headphones])
    }

    func testConnectedDevicesAreNotListedAsDisconnected() {
        let outputs = [OutputDevice(id: 1, uid: "BuiltInSpeakerDevice", name: "Altavoces del Mac"),
                       OutputDevice(id: 2, uid: "AA-BB-CC-DD-EE-FF:output", name: "Altavoz")]
        XCTAssertEqual(BluetoothOutputs.disconnected([speaker, headphones], outputs: outputs), [headphones])
        XCTAssertEqual(BluetoothOutputs.disconnected([speaker], outputs: []), [speaker])
    }
}
