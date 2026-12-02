@testable import LurosBuild
import LurosCore
import LurosProject
import Foundation
import XCTest

/// `LUROS_OBF_STR` / `LUROS_OBF_NSSTR` rewriting: only a constant literal
/// inside the macro is replaced, comments and unrelated strings are left
/// alone, and the literal never survives as plain bytes in the expression.
final class ObfuscationSupportTests: XCTestCase {
    private let key: (Int) -> [UInt8] = { count in Array(repeating: 0x5A, count: count) }

    func testACStringBecomesAnEncryptedExpression() throws {
        let source = #"const char *s = LUROS_OBF_STR("hello");"#
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .c,
            objcARC: false,
            filePath: "Sources/a.c",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertFalse(rewritten.contains("\"hello\""), rewritten)
        // 'h' ^ 0x5A is 0x32: the cipher bytes are what the object file holds.
        XCTAssertTrue(rewritten.contains("0x32"), rewritten)
        XCTAssertTrue(rewritten.contains("_b"), "the decoded bytes come from a buffer: \(rewritten)")
    }

    func testAnObjCStringLiteralBecomesAnNSString() throws {
        let source = #"NSString *s = LUROS_OBF_NSSTR("secret");"#
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .objc,
            objcARC: true,
            filePath: "Sources/a.m",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertFalse(rewritten.contains("\"secret\""), rewritten)
        XCTAssertTrue(rewritten.contains("NSString"), rewritten)
        XCTAssertFalse(rewritten.contains("autorelease"), "ARC needs no autorelease: \(rewritten)")
    }

    func testASwiftStringBecomesADecodedString() throws {
        let source = #"let s = LUROS_OBF_STR("swift-secret")"#
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .swift,
            objcARC: false,
            filePath: "Sources/a.swift",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertFalse(rewritten.contains("\"swift-secret\""), rewritten)
        XCTAssertTrue(rewritten.contains("String(decoding:"), rewritten)
    }

    func testCommentsAndUnrelatedStringsAreUntouched() throws {
        let source = """
        // LUROS_OBF_STR("in a comment")
        /* LUROS_OBF_NSSTR("in a block comment") */
        const char *a = "plain";
        const char *b = LUROS_OBF_STR("wrapped");
        """
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .c,
            objcARC: false,
            filePath: "Sources/a.c",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertTrue(rewritten.contains(#"// LUROS_OBF_STR("in a comment")"#), rewritten)
        XCTAssertTrue(rewritten.contains(#""plain""#), rewritten)
        XCTAssertFalse(rewritten.contains(#""wrapped""#), rewritten)
    }

    /// The replacement keeps the source's line count, so a compiler
    /// diagnostic still names the line the reader wrote.
    func testTheLineCountIsKept() throws {
        let source = "\n\nconst char *s = LUROS_OBF_STR(\"x\");\n\n"
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .c,
            objcARC: false,
            filePath: "Sources/a.c",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertEqual(rewritten.filter { $0 == "\n" }.count, source.filter { $0 == "\n" }.count)
    }

    func testANonLiteralIsRefused() {
        let source = #"const char *s = LUROS_OBF_STR(name);"#
        XCTAssertThrowsError(try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .c,
            objcARC: false,
            filePath: "Sources/a.c",
            randomBytes: key,
        )) { error in
            XCTAssertTrue(String(describing: error).contains("constant string literal"), "\(error)")
        }
    }

    func testInterpolationInSwiftIsRefused() {
        let source = #"let s = LUROS_OBF_STR("a \(value)")"#
        XCTAssertThrowsError(try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .swift,
            objcARC: false,
            filePath: "Sources/a.swift",
            randomBytes: key,
        ))
    }

    func testTheMarkerIsFoundOnlyWhereItIsUsed() {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("luros-obf-\(UUID().uuidString.prefix(8))")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let used = scratch.appendingPathComponent("a.c")
        let plain = scratch.appendingPathComponent("b.c")
        try? Data(#"LUROS_OBF_STR("x")"#.utf8).write(to: used)
        try? Data("int x;".utf8).write(to: plain)
        XCTAssertTrue(ObfuscationSupport.containsMarker(in: [used.path]))
        XCTAssertFalse(ObfuscationSupport.containsMarker(in: [plain.path]))
        XCTAssertTrue(ObfuscationSupport.swiftPassthroughStub.contains("func LUROS_OBF_STR"))
    }

    func testRawSwiftStringsAreUntouched() throws {
        let source = """
        let raw = #"contains "quote" and LUROS_OBF_STR("fake")"#
        let real = LUROS_OBF_STR("real-secret")
        """
        let (rewritten, count) = try ObfuscationSupport.rewriteStrings(
            in: source,
            language: .swift,
            objcARC: false,
            filePath: "Sources/a.swift",
            randomBytes: key,
        )
        XCTAssertEqual(count, 1)
        XCTAssertTrue(rewritten.contains(#"LUROS_OBF_STR("fake")"#), rewritten)
        XCTAssertFalse(rewritten.contains(#""real-secret""#), rewritten)
    }

    func testGenerateObjCMapScansSourceHeadersAndKeepsProtectedSymbols() throws {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("luros-objcmap-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch.appendingPathComponent("Sources"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let root = URL(fileURLWithPath: CanonicalPath.resolve(scratch.path)!)

        let header = """
        @protocol ForwardOnly;
        @protocol SecretProtocol <NSObject>
        - (void)performSecretOperation;
        @end
        @interface SecretManager : NSObject <SecretProtocol>
        @property (nonatomic, copy) NSString *keptProp;
        - (void)handleInternalCommand:(id)cmd;
        @end
        @interface HookedTarget : NSObject
        @end
        """
        let impl = """
        #import "SecretManager.h"
        @implementation SecretManager
        - (void)performSecretOperation {}
        - (void)handleInternalCommand:(id)cmd {}
        @end
        """
        let headerURL = root.appendingPathComponent("Sources/SecretManager.h")
        let implURL = root.appendingPathComponent("Sources/SecretManager.m")
        try Data(header.utf8).write(to: headerURL)
        try Data(impl.utf8).write(to: implURL)

        let product = ProjectDocument.Product(
            id: "tweak",
            type: .dylib,
            name: "Tweak",
            sources: ["Sources/*.m"],
        )
        let outDir = root.appendingPathComponent("work/obfuscation")
        let generated = try ObfuscationSupport.generateObjCMap(
            product: product,
            objcFiles: [(full: implURL.path, relative: "Sources/SecretManager.m")],
            projectRoot: root,
            tweakFilter: ProjectDocument.TweakFilter(dylib: "tweak", classes: ["HookedTarget"]),
            swiftHeaderPath: nil,
            excludes: ["performSecretOperation"],
            outputDirectory: outDir,
        )
        let mapHeader = try String(contentsOfFile: generated.headerPath, encoding: .utf8)
        XCTAssertTrue(mapHeader.contains("#define SecretManager _l_"), mapHeader)
        XCTAssertTrue(mapHeader.contains("#define SecretProtocol _l_"), mapHeader)
        XCTAssertTrue(mapHeader.contains("#define handleInternalCommand _l_"), mapHeader)
        XCTAssertFalse(mapHeader.contains("ForwardOnly"), mapHeader)
        XCTAssertFalse(mapHeader.contains("ForwardOnl"), mapHeader)
        XCTAssertFalse(mapHeader.contains("HookedTarget"), mapHeader)
        XCTAssertFalse(mapHeader.contains("performSecretOperation"), mapHeader)
        XCTAssertFalse(mapHeader.contains("keptProp"), mapHeader)
    }
}
