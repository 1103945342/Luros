import LurosCore
@testable import LurosProject
import Foundation
import XCTest

/// `configurations.<Debug|Release>.obfuscation`: the members the description
/// carries, the one combination the schema cannot refuse, and what turning
/// one on does to the build description Confirm mode compares.
final class ObfuscationTests: XCTestCase {
    private func document(_ obfuscation: String?, product: String) throws -> ProjectDocument {
        let configuration = obfuscation.map { #", "obfuscation": \#($0)"# } ?? ""
        let text = """
        {
          "schemaVersion": 1,
          "projectID": "00000000-0000-4000-8000-00000000b0b1",
          "kind": "cli",
          "template": {
            "extensionID": "com.fluoxetine.luros.dev.cli",
            "templateID": "c",
            "version": "0.1.2",
            "digest": "sha256:\(String(repeating: "a", count: 64))"
          },
          "environment": {
            "toolchain": {"id": "clt-27.0-sample", "digest": "sha256:\(String(repeating: "1", count: 64))"},
            "sdk": {"id": "iPhoneOS27.0-00000000", "digest": "sha256:\(String(repeating: "2", count: 64))"}
          },
          "language": "c",
          "deploymentTarget": "16.0",
          "architectures": {"rootless": ["arm64"]},
          "configurations": {
            "Debug": {"optimization": "0", "debugInfo": true},
            "Release": {"optimization": "2", "debugInfo": true\(configuration)}
          },
          "products": [\(product)],
          "build": {"steps": [
            {"type": "compile", "product": "tool"},
            {"type": "link", "product": "tool"},
            {"type": "lipo", "product": "tool"},
            {"type": "sign", "product": "tool", "identity": "adhoc"}
          ]},
          "package": {
            "id": "com.example.tool",
            "name": "Tool",
            "version": "0.0.1",
            "description": "A tool.",
            "author": "Luros User",
            "section": "Development",
            "layout": [{"path": "/usr/bin/tool", "product": "tool"}]
          }
        }
        """
        return try ProjectDocument(document: StrictJSON.parse(Data(text.utf8)))
    }

    private let executable = #"{"id": "tool", "type": "executable", "name": "tool", "sources": ["Sources/*.c"]}"#
    private let dylib = #"{"id": "tool", "type": "dylib", "name": "tool", "sources": ["Sources/*.c"]}"#

    func testObfuscationIsOptionalAndOffWhenAbsent() throws {
        let project = try document(nil, product: executable)
        XCTAssertNil(project.configurations.Release.obfuscation)
        XCTAssertFalse(project.configurations.Release.obfuscation?.isActive ?? false)
    }

    func testEveryMemberIsAccepted() throws {
        let members = """
        {
          "deadStrip": true,
          "hideInlines": true,
          "swiftReflection": "without-names",
          "stripAll": true,
          "cxxObfusheader": true,
          "stringEncryption": true,
          "objcHeaderMap": "Sources/Rename.h",
          "autoObjCRename": true,
          "objcExclude": ["LurosKept", "doLurosWork:"],
          "clangPassPlugins": ["Tools/libObf.dylib"],
          "swiftPassPlugins": ["Tools/libSwiftObf.dylib"]
        }
        """
        let project = try document(members, product: executable)
        let obfuscation = try XCTUnwrap(project.configurations.Release.obfuscation)
        XCTAssertEqual(obfuscation.swiftReflection, .withoutNames)
        XCTAssertTrue(obfuscation.isActive)
        XCTAssertEqual(ProjectValidation.semanticErrors(project), [])
    }

    /// `stripAll` on a project with no app or executable would strip a dylib
    /// another process loads, so the description refuses that combination.
    func testStripAllIsRefusedWithoutAnAppOrExecutable() throws {
        let project = try document(#"{"stripAll": true}"#, product: dylib)
        XCTAssertTrue(
            ProjectValidation.semanticErrors(project).contains {
                $0.hasPrefix("/configurations/Release/obfuscation/stripAll: ")
            },
        )
        let accepted = try document(#"{"stripAll": true}"#, product: executable)
        XCTAssertFalse(
            ProjectValidation.semanticErrors(accepted).contains { $0.contains("obfuscation/stripAll") },
        )
    }

    func testAnUnknownReflectionLevelIsRefused() throws {
        let text = """
        {"configurations": {"Debug": {"optimization": "0", "debugInfo": true},
         "Release": {"optimization": "2", "debugInfo": true, "obfuscation": {"swiftReflection": "some"}}}}
        """
        let errors = try ProjectValidation.errors(StrictJSON.parse(Data(text.utf8)))
        XCTAssertTrue(errors.contains { $0.contains("obfuscation/swiftReflection") }, "\(errors)")
    }

    /// Turning a member on is a description edit, so the build digest moves;
    /// the packaging digest does not.
    func testTurningObfuscationOnMovesTheBuildDigestOnly() throws {
        let root = try scratchDirectory("luros-obfuscation")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>".utf8)
            .write(to: root.appendingPathComponent("Tool.entitlements"))
        try Data("int main(void) { return 0; }\n".utf8)
            .write(to: root.appendingPathComponent("main.c"))

        func manifest(_ obfuscation: String?) -> Data {
            let configuration = obfuscation.map { #", "obfuscation": \#($0)"# } ?? ""
            return Data("""
            {
              "schemaVersion": 1,
              "projectID": "00000000-0000-4000-8000-00000000b0b2",
              "kind": "cli",
              "template": {
                "extensionID": "com.fluoxetine.luros.dev.cli",
                "templateID": "c",
                "version": "0.1.2",
                "digest": "sha256:\(String(repeating: "a", count: 64))"
              },
              "environment": {
                "toolchain": {"id": "clt-27.0-sample", "digest": "sha256:\(String(repeating: "1", count: 64))"},
                "sdk": {"id": "iPhoneOS27.0-00000000", "digest": "sha256:\(String(repeating: "2", count: 64))"}
              },
              "language": "c",
              "deploymentTarget": "16.0",
              "architectures": {"rootless": ["arm64"]},
              "configurations": {
                "Debug": {"optimization": "0", "debugInfo": true},
                "Release": {"optimization": "2", "debugInfo": true\(configuration)}
              },
              "products": [{
                "id": "tool", "type": "executable", "name": "tool",
                "sources": ["Sources/*.c"], "entitlements": "Tool.entitlements"
              }],
              "build": {"steps": [
                {"type": "compile", "product": "tool"},
                {"type": "link", "product": "tool"},
                {"type": "lipo", "product": "tool"},
                {"type": "sign", "product": "tool", "identity": "adhoc"}
              ]},
              "package": {
                "id": "com.example.tool",
                "name": "Tool",
                "version": "0.0.1",
                "description": "A tool.",
                "author": "Luros User",
                "section": "Development",
                "layout": [{"path": "/usr/bin/tool", "product": "tool"}]
              }
            }
            """.utf8)
        }

        try Data("int main(void) { return 0; }\n".utf8)
            .write(to: root.appendingPathComponent("main.c"))
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Sources"),
            withIntermediateDirectories: true,
        )
        try Data("int main(void) { return 0; }\n".utf8)
            .write(to: root.appendingPathComponent("Sources/main.c"))

        let file = root.appendingPathComponent(ProjectStore.projectFileName)
        try manifest(nil).write(to: file)
        let plain = try ApprovalDigests.compute(projectAt: root)

        try manifest(#"{"deadStrip": true, "stringEncryption": true}"#).write(to: file)
        let protected = try ApprovalDigests.compute(projectAt: root)

        XCTAssertNotEqual(protected.build.digest, plain.build.digest, "the build description carries the settings")
        XCTAssertEqual(protected.packaging.digest, plain.packaging.digest, "the package is unchanged")
    }
}
