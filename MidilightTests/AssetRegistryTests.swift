import XCTest
@testable import Midilight

@MainActor
final class AssetRegistryTests: XCTestCase {

    private var tempRoot: URL!

    override func setUp() async throws {
        tempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("midilight_registry_test_\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    func testBuiltInPresetsLoadAndCRUDWorks() throws {
        let registry = AssetRegistry(userRootURL: tempRoot, bundle: .main)
        XCTAssertFalse(registry.pianos.isEmpty, "Bundled default piano should load")
        XCTAssertGreaterThanOrEqual(registry.environments.count, 5)
        XCTAssertGreaterThanOrEqual(registry.masterFXPresets.count, 4)
        XCTAssertEqual(registry.visualizers.count, 7)

        // Save & delete custom Environment
        let customEnv = EnvironmentPreset(name: "My Attic Studio", roomType: .smallRoom, wetDryMix: 15.0)
        let savedEnv = try registry.saveEnvironment(customEnv)
        XCTAssertTrue(registry.environments.contains(where: { $0.id == savedEnv.id }))
        try registry.deleteEnvironment(savedEnv)
        XCTAssertFalse(registry.environments.contains(where: { $0.id == savedEnv.id }))

        // Built-in cannot be deleted
        if let builtIn = registry.environments.first(where: { $0.isBuiltIn }) {
            XCTAssertThrowsError(try registry.deleteEnvironment(builtIn))
        }
    }

    func testCustomMetalShaderValidation() throws {
        let registry = AssetRegistry(userRootURL: tempRoot, bundle: .main)

        // Invalid Metal source should fail compilation
        let badURL = tempRoot.appendingPathComponent("broken.metal")
        try "this is not valid metal code !!!".write(to: badURL, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try registry.importFile(at: badURL))

        // Valid Metal fragment shader should pass and register
        let goodSource = """
        #include <metal_stdlib>
        using namespace metal;
        fragment float4 custom_test_fragment(float4 pos [[position]]) {
            return float4(0.1, 0.2, 0.4, 1.0);
        }
        """
        let goodURL = tempRoot.appendingPathComponent("valid_test_shader.metal")
        try goodSource.write(to: goodURL, atomically: true, encoding: .utf8)
        let result = try registry.importFile(at: goodURL)
        if case .customShader(let shaderID, _) = result {
            XCTAssertEqual(shaderID, "valid_test_shader")
            XCTAssertNotNil(registry.customShaders["valid_test_shader"])
        } else {
            XCTFail("Expected .customShader import result")
        }
    }
}
