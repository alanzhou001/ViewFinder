import XCTest

final class LaunchConfigurationTests: XCTestCase {
    func testHostDeclaresOnlyTheExpectedPermissionPurposes() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let expected: Set<String> = [
            "NSCameraUsageDescription", "NSMicrophoneUsageDescription",
            "NSPhotoLibraryAddUsageDescription", "NSMotionUsageDescription"
        ]
        let declared = Set(info.keys.filter { $0.hasSuffix("UsageDescription") })
        XCTAssertEqual(declared, expected)
        for key in expected {
            let purpose = try XCTUnwrap(info[key] as? String, key)
            XCTAssertFalse(purpose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, key)
        }
    }
}
