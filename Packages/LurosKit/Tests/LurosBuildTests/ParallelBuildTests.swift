import LurosBuild
import LurosCore
import LurosProject
import Foundation
import XCTest

/// The build's use of the device's cores: a Debug product's Swift files go to
/// the driver's batch mode, one object each, and a Release product keeps
/// whole-module optimisation. The tools are the Mac's own, as everywhere in
/// these pipeline tests.
final class ParallelBuildTests: XCTestCase {
    /// Three Swift files in a Debug build: one `swiftc` invocation, told to
    /// run its own jobs, and one object per file for the link to take.
    func testADebugProductCompilesEachSwiftFileAsItsOwnObject() throws {
        let fixture = try makeFixture(label: "parallel-debug")
        defer { try? FileManager.default.removeItem(at: fixture.scratch) }
        let reporter = Collector()
        let products = try run(fixture, configuration: .debug, reporter: reporter)
        XCTAssertEqual(reporter.diagnostics.filter { $0.severity == .error }, [])

        let target = "-target \(try architecture(fixture))-apple-ios\(fixture.inputs.project.deploymentTarget)"
        let swift = try XCTUnwrap(
            NativeBuild.command(in: reporter, target, "-module-name Parallel"),
            "\(reporter.lines.suffix(20).joined(separator: "\n"))"
        )
        XCTAssertTrue(swift.contains("-enable-batch-mode"), "a Debug build batches: \(swift)")
        XCTAssertTrue(swift.contains("-j "), "and says how many jobs: \(swift)")
        XCTAssertTrue(swift.contains("-output-file-map"), "and where each object goes: \(swift)")
        XCTAssertFalse(swift.contains("-wmo"), "Debug is not whole-module: \(swift)")

        let objects = NativeBuild.swiftObjects(product: "tool", arch: try architecture(fixture), in: fixture.inputs.workDirectory)
        XCTAssertEqual(objects.count, 3, "one object per source: \(objects)")

        let link = try XCTUnwrap(
            NativeBuild.command(in: reporter, target, "-o " + fixture.inputs.workDirectory.appendingPathComponent("link/tool").path),
            "no link"
        )
        for object in objects {
            XCTAssertTrue(link.contains(object), "the link takes every object: \(object)\n\(link)")
        }
        let built = try XCTUnwrap(try XCTUnwrap(products).product("tool"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: built.executable))
    }

    /// A Release build ships what whole-module optimisation makes, so it is
    /// still one frontend, one object — and the batch flags are not there.
    func testAReleaseProductKeepsWholeModuleOptimisation() throws {
        let fixture = try makeFixture(label: "parallel-release")
        defer { try? FileManager.default.removeItem(at: fixture.scratch) }
        let reporter = Collector()
        _ = try run(fixture, configuration: .release, reporter: reporter)
        XCTAssertEqual(reporter.diagnostics.filter { $0.severity == .error }, [])

        let target = "-target \(try architecture(fixture))-apple-ios\(fixture.inputs.project.deploymentTarget)"
        let swift = try XCTUnwrap(
            NativeBuild.command(in: reporter, target, "-module-name Parallel"),
            "\(reporter.lines.suffix(20).joined(separator: "\n"))"
        )
        XCTAssertTrue(swift.contains("-wmo"), "Release keeps whole-module optimisation: \(swift)")
        XCTAssertFalse(swift.contains("-enable-batch-mode"), "and no batch mode: \(swift)")

        let objects = NativeBuild.swiftObjects(product: "tool", arch: try architecture(fixture), in: fixture.inputs.workDirectory)
        XCTAssertEqual(objects.count, 1, "one object for the whole product: \(objects)")
    }

    /// `LUROS_BUILD_JOBS=1` is the serial build this used to be, for a device
    /// that gets slower with more compilers or a test that wants it.
    func testTheEnvironmentCanSendTheBuildBackToOneJob() throws {
        setenv("LUROS_BUILD_JOBS", "1", 1)
        defer { unsetenv("LUROS_BUILD_JOBS") }
        let fixture = try makeFixture(label: "parallel-one-job")
        defer { try? FileManager.default.removeItem(at: fixture.scratch) }
        let reporter = Collector()
        _ = try run(fixture, configuration: .debug, reporter: reporter)
        XCTAssertEqual(reporter.diagnostics.filter { $0.severity == .error }, [])

        let target = "-target \(try architecture(fixture))-apple-ios\(fixture.inputs.project.deploymentTarget)"
        let swift = try XCTUnwrap(
            NativeBuild.command(in: reporter, target, "-module-name Parallel"),
            "\(reporter.lines.suffix(20).joined(separator: "\n"))"
        )
        XCTAssertTrue(swift.contains("-j 1"), "one driver job: \(swift)")
        XCTAssertTrue(
            reporter.lines.contains { $0.hasPrefix("swift Parallel:") && $0.contains("one job") },
            "and the build says so: \(reporter.lines.filter { $0.hasPrefix("swift ") })"
        )
    }

    // MARK: Fixture

    private struct Fixture {
        var scratch: URL
        var created: ProjectStore.Created
        var inputs: BuildInputs
    }

    private func makeFixture(label: String) throws -> Fixture {
        let registry = try NativeBuild.requireTools()
        let scratch = try scratchDirectory("luros-\(label)")
        let (home, store) = try makeHome(in: scratch)
        let catalog = ExtensionCatalog(directory: Repository.extensions)
        let created = try store.create(
            templateID: "com.fluoxetine.luros.dev.cli/c",
            name: "Parallel",
            values: [:],
            catalog: catalog,
            registry: registry
        )
        let root = created.root
        try FileManager.default.removeItem(at: root.appendingPathComponent("Sources/main.c"))
        try NativeBuild.write(Self.main, to: "Sources/main.swift", in: root)
        try NativeBuild.write(Self.helper, to: "Sources/Helper.swift", in: root)
        try NativeBuild.write(Self.more, to: "Sources/Nested/More.swift", in: root)
        try NativeBuild.describe(Self.product, in: root)
        let inputs = try NativeBuild.inputs(
            created,
            bootstrap: .rootless,
            label: label,
            store: store,
            catalog: catalog,
            registry: registry,
            home: home
        )
        return Fixture(scratch: scratch, created: created, inputs: inputs)
    }

    private func run(
        _ fixture: Fixture,
        configuration: ConfigurationName,
        reporter: Collector,
    ) throws -> BuildProducts? {
        var inputs = fixture.inputs
        inputs.configuration = configuration
        do {
            return try BuildPipeline(inputs: inputs, reporter: reporter, cancellation: BuildCancellation()).run()
        } catch {
            XCTFail("\(error)\n\(reporter.lines.suffix(40).joined(separator: "\n"))")
            return nil
        }
    }

    private func architecture(_ fixture: Fixture) throws -> Architecture {
        let architectures = try XCTUnwrap(fixture.inputs.project.architectures[.rootless])
        return try XCTUnwrap(architectures.first)
    }

    private static let main = """
    print("parallel " + Helper.value())
    print(More.value())
    """

    private static let helper = """
    enum Helper {
        static func value() -> String { "helper" }
    }
    """

    private static let more = """
    enum More {
        static func value() -> String { "more" }
    }
    """

    private static let product: [String: Any] = [
        "id": "tool",
        "type": "executable",
        "name": "Parallel",
        "sources": ["Sources/**/*.swift"],
        "entitlements": "Packaging/Tool.entitlements",
    ]
}