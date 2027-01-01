// Swift · EditorTestInputs.swift · iOS simulator · stage byte-identical test inputs
#if targetEnvironment(simulator)
import Foundation
import ProbeCore
import XCTest

enum EditorTestInputs {
    static func load(_ bundle: Bundle, into directory: URL) throws -> [String: URL] {
        let manifest = try XCTUnwrap(bundle.url(forResource: "fixture-checksums", withExtension: "txt"))
        let expected = try String(contentsOf: manifest, encoding: .utf8).split(separator: "\n")
        var inputs: [String: URL] = [:]
        for line in expected {
            let parts = String(line).components(separatedBy: "  ")
            guard parts.count == 2, parts[1].range(of: #"^[a-z0-9-]+-source\.(jpeg|heic|png|mp4|mov)$"#,
                                                   options: .regularExpression) != nil,
                  inputs[parts[1]] == nil else { throw CocoaError(.fileReadCorruptFile) }
            let name = parts[1]
            let bytes = try XCTUnwrap(bundle.url(forResource: name, withExtension: "bin"), name)
            let url = directory.appendingPathComponent(name)
            try FileManager.default.copyItem(at: bytes, to: url)
            let hash = try WholeFileDigest.sha256(url)
            guard hash == parts[0] else {
                XCTFail("Fixture bytes changed before editing: \(name)")
                throw CocoaError(.fileReadCorruptFile)
            }
            inputs[name] = url
        }
        #if EDITOR_DISPOSABLE_PHOTOS
        XCTAssertEqual(inputs.count, 12)
        #endif
        print("EDITOR_FIXTURES_OK \(inputs.count)")
        return inputs
    }
}
#endif
