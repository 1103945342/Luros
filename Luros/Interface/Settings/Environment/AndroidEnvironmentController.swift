import LurosProtocol
import UIKit

/// Settings ▸ Environment ▸ Android: manages the on-device Android development
/// toolchain (OpenJDK 17, Android SDK, Build-Tools, Gradle, Platform-Tools ADB,
/// optional CMake/NDK r27d), wireless ADB pairing & devices, custom mirror URL,
/// and managed Release keystores.
final class AndroidEnvironmentController: UITableViewController {
    private enum Section: Int, CaseIterable {
        case overview
        case components
        case devices
        case signing
    }

    private var status: AndroidStatusResponse?
    private var catalog: [AndroidCatalogItem] = []
    private var devices: [AndroidDevice] = []
    private var keystores: [AndroidKeystoreSummary] = []
    private var loading = true
    private var activeStatusText: String?
    private var loadTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?

    init() {
        super.init(style: .insetGrouped)
        title = String(localized: "Android")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        let refresh = UIBarButtonItem(
            image: UIImage(systemName: "arrow.clockwise"),
            style: .plain,
            target: self,
            action: #selector(refreshTapped)
        )
        refresh.accessibilityLabel = String(localized: "Refresh")
        navigationItem.rightBarButtonItem = refresh
        reloadAll()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        loadTask?.cancel()
    }

    @objc private func refreshTapped() {
        reloadAll()
    }

    private func reloadAll() {
        loadTask?.cancel()
        loading = true
        tableView.reloadData()
        loadTask = Task { [weak self] in
            async let statusResult = try? LurosService.app.androidStatus()
            async let catalogResult = try? LurosService.app.androidCatalog()
            async let devicesResult = try? LurosService.app.androidDevices()
            async let keystoresResult = try? LurosService.app.androidKeystoreList()

            let (s, c, d, k) = await (statusResult, catalogResult, devicesResult, keystoresResult)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self else { return }
                self.status = s
                self.catalog = c?.items ?? []
                self.devices = d?.devices ?? []
                self.keystores = k?.keystores ?? []
                self.loading = false
                self.tableView.reloadData()
            }
        }
    }

    // MARK: - Table

    override func numberOfSections(in tableView: UITableView) -> Int {
        Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .overview: String(localized: "Android Runtime")
        case .components: String(localized: "Components")
        case .devices: String(localized: "Wireless ADB")
        case .signing: String(localized: "Release Signing & Mirror")
        case nil: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        switch Section(rawValue: section) {
        case .overview:
            if let activeStatusText {
                return activeStatusText
            }
            return String(localized: "Base Suite installs OpenJDK 17, Android API 35, Build-Tools, Gradle 8.7, and Wireless ADB. NDK adds CMake 3.22.1, Ninja, and selective arm64-v8a NDK r27d (~266 MB).")
        case .devices:
            return String(localized: "Enable Wireless debugging in Developer options on your Android device, pair once, then connect over Wi-Fi.")
        default:
            return nil
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section) {
        case .overview: 4
        case .components: catalog.count
        case .devices: devices.count + 2
        case .signing: keystores.count + 2
        case nil: 0
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.accessoryType = .none
        cell.selectionStyle = .default

        switch Section(rawValue: indexPath.section) {
        case .overview:
            switch indexPath.row {
            case 0:
                content.text = String(localized: "Status")
                if loading {
                    content.secondaryText = String(localized: "Checking…")
                } else if let status {
                    let base = status.baseReady ? String(localized: "Base Ready") : String(localized: "Base Not Installed")
                    let ndk = status.ndkReady ? String(localized: "NDK Ready") : String(localized: "NDK Optional")
                    content.secondaryText = "\(base) · \(ndk)"
                } else {
                    content.secondaryText = String(localized: "Unavailable")
                }
                cell.selectionStyle = .none
            case 1:
                content.text = status?.baseReady == true
                    ? String(localized: "Reinstall Base Suite")
                    : String(localized: "Install Base Suite")
                content.textProperties.color = view.tintColor
                cell.selectionStyle = operationTask == nil ? .default : .none
            case 2:
                content.text = status?.ndkReady == true
                    ? String(localized: "Reinstall NDK & CMake")
                    : String(localized: "Install NDK & CMake")
                content.textProperties.color = view.tintColor
                cell.selectionStyle = operationTask == nil ? .default : .none
            default:
                content.text = String(localized: "Run Self-Test")
                content.textProperties.color = view.tintColor
                cell.selectionStyle = operationTask == nil ? .default : .none
            }

        case .components:
            let item = catalog[indexPath.row]
            let installed = status?.components.first { $0.id == item.id }
            content.text = item.displayName
            let sizeText = ByteCountFormatter.string(fromByteCount: item.downloadBytes, countStyle: .file)
            if let installed {
                let testMark = installed.selfTestPassed ? String(localized: "Verified") : String(localized: "Check Failed")
                content.secondaryText = "\(String(localized: "Installed")) · \(installed.version) · \(testMark)"
                cell.accessoryType = .checkmark
            } else {
                content.secondaryText = "\(item.version) · \(sizeText)"
                cell.accessoryType = .disclosureIndicator
            }

        case .devices:
            if indexPath.row < devices.count {
                let device = devices[indexPath.row]
                content.text = device.model ?? device.serial
                content.secondaryText = "\(device.serial) · \(device.state)"
                cell.selectionStyle = .none
            } else if indexPath.row == devices.count {
                content.text = String(localized: "Pair Wireless Device…")
                content.textProperties.color = view.tintColor
            } else {
                content.text = String(localized: "Connect Device…")
                content.textProperties.color = view.tintColor
            }

        case .signing:
            if indexPath.row < keystores.count {
                let ks = keystores[indexPath.row]
                content.text = ks.id
                content.secondaryText = "\(ks.alias) · \(ks.relativePath)"
                cell.selectionStyle = .none
            } else if indexPath.row == keystores.count {
                content.text = String(localized: "Create Release Keystore…")
                content.textProperties.color = view.tintColor
            } else {
                content.text = String(localized: "Download Mirror")
                content.secondaryText = status?.mirrorBaseURL ?? String(localized: "Official (dl.google.com)")
                cell.accessoryType = .disclosureIndicator
            }

        case nil:
            break
        }

        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section) {
        case .overview:
            guard operationTask == nil else { return }
            switch indexPath.row {
            case 1: runInstall(componentIDs: ["base"])
            case 2: runInstall(componentIDs: ["ndk"])
            case 3: runSelfTest()
            default: break
            }

        case .components:
            guard operationTask == nil else { return }
            let item = catalog[indexPath.row]
            if status?.components.contains(where: { $0.id == item.id }) == true {
                confirmRemove(item)
            } else {
                runInstall(componentIDs: [item.id])
            }

        case .devices:
            if indexPath.row == devices.count {
                promptPairDevice()
            } else if indexPath.row == devices.count + 1 {
                promptConnectDevice()
            }

        case .signing:
            if indexPath.row == keystores.count {
                promptCreateKeystore()
            } else if indexPath.row == keystores.count + 1 {
                promptMirrorURL()
            }

        case nil:
            break
        }
    }

    // MARK: - Actions

    private func runInstall(componentIDs: [String]) {
        activeStatusText = String(localized: "Installing Android components…")
        tableView.reloadData()
        operationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let handle = try await LurosService.app.androidInstall(
                    componentIDs: componentIDs,
                    mirrorBaseURL: self.status?.mirrorBaseURL
                )
                for try await event in LurosService.app.events(of: handle) {
                    if let stage = event.payload?["stage"]?.stringValue {
                        await MainActor.run {
                            self.activeStatusText = stage
                            self.tableView.reloadSections(IndexSet(integer: Section.overview.rawValue), with: .none)
                        }
                    }
                }
                await MainActor.run {
                    self.activeStatusText = nil
                    self.operationTask = nil
                    self.reloadAll()
                }
            } catch {
                await MainActor.run {
                    self.activeStatusText = nil
                    self.operationTask = nil
                    self.presentMessage(title: String(localized: "Android Setup Failed"), message: error.localizedDescription)
                    self.tableView.reloadData()
                }
            }
        }
    }

    private func runSelfTest() {
        activeStatusText = String(localized: "Running self-test…")
        tableView.reloadData()
        operationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let handle = try await LurosService.app.androidSelfTest(includeNDK: self.status?.ndkReady == true)
                for try await _ in LurosService.app.events(of: handle) {}
                await MainActor.run {
                    self.activeStatusText = nil
                    self.operationTask = nil
                    self.reloadAll()
                }
            } catch {
                await MainActor.run {
                    self.activeStatusText = nil
                    self.operationTask = nil
                    self.presentMessage(title: String(localized: "Self-Test Failed"), message: error.localizedDescription)
                    self.tableView.reloadData()
                }
            }
        }
    }

    private func confirmRemove(_ item: AndroidCatalogItem) {
        let alert = UIAlertController(
            title: item.displayName,
            message: String(localized: "Remove this Android component from the device?"),
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Remove"), style: .destructive) { [weak self] _ in
            guard let self else { return }
            self.operationTask = Task {
                do {
                    let handle = try await LurosService.app.androidRemove(componentIDs: [item.id])
                    for try await _ in LurosService.app.events(of: handle) {}
                    await MainActor.run {
                        self.operationTask = nil
                        self.reloadAll()
                    }
                } catch {
                    await MainActor.run {
                        self.operationTask = nil
                        self.presentMessage(title: String(localized: "Remove Failed"), message: error.localizedDescription)
                    }
                }
            }
        })
        present(alert, animated: true)
    }

    private func promptPairDevice() {
        let alert = UIAlertController(
            title: String(localized: "Pair Wireless Device"),
            message: String(localized: "Enter the IP address:port and 6-digit pairing code shown in Wireless debugging."),
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = "192.168.1.20:37123" }
        alert.addTextField {
            $0.placeholder = "123456"
            $0.keyboardType = .numberPad
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Pair"), style: .default) { [weak self] _ in
            let address = alert.textFields?[0].text ?? ""
            let code = alert.textFields?[1].text ?? ""
            Task { [weak self] in
                do {
                    let reply = try await LurosService.app.androidPair(address: address, pairingCode: code)
                    await MainActor.run {
                        self?.presentMessage(
                            title: reply.succeeded ? String(localized: "Paired") : String(localized: "Pairing Failed"),
                            message: reply.output
                        )
                        self?.reloadAll()
                    }
                } catch {
                    await MainActor.run {
                        self?.presentMessage(title: String(localized: "Pairing Failed"), message: error.localizedDescription)
                    }
                }
            }
        })
        present(alert, animated: true)
    }

    private func promptConnectDevice() {
        let alert = UIAlertController(
            title: String(localized: "Connect Device"),
            message: String(localized: "Enter the wireless debugging IP address:port."),
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = "192.168.1.20:5555" }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Connect"), style: .default) { [weak self] _ in
            let address = alert.textFields?[0].text ?? ""
            Task { [weak self] in
                do {
                    let reply = try await LurosService.app.androidConnect(address: address)
                    await MainActor.run {
                        self?.presentMessage(
                            title: reply.succeeded ? String(localized: "Connected") : String(localized: "Connection Failed"),
                            message: reply.output
                        )
                        self?.reloadAll()
                    }
                } catch {
                    await MainActor.run {
                        self?.presentMessage(title: String(localized: "Connection Failed"), message: error.localizedDescription)
                    }
                }
            }
        })
        present(alert, animated: true)
    }

    private func promptCreateKeystore() {
        let alert = UIAlertController(
            title: String(localized: "Create Release Keystore"),
            message: String(localized: "Generates a local RSA-2048 keystore stored under Android/keystores/."),
            preferredStyle: .alert
        )
        alert.addTextField { $0.placeholder = "release" }
        alert.addTextField {
            $0.placeholder = String(localized: "Password (at least 6 characters)")
            $0.isSecureTextEntry = true
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Create"), style: .default) { [weak self] _ in
            let id = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "release"
            let pass = alert.textFields?[1].text ?? ""
            guard pass.count >= 6 else {
                self?.presentMessage(
                    title: String(localized: "Invalid Password"),
                    message: String(localized: "Keystore password must be at least 6 characters.")
                )
                return
            }
            Task { [weak self] in
                do {
                    _ = try await LurosService.app.androidKeystoreCreate(
                        id: id.isEmpty ? "release" : id,
                        storePassword: pass,
                        keyPassword: pass
                    )
                    await MainActor.run { self?.reloadAll() }
                } catch {
                    await MainActor.run {
                        self?.presentMessage(title: String(localized: "Keystore Error"), message: error.localizedDescription)
                    }
                }
            }
        })
        present(alert, animated: true)
    }

    private func promptMirrorURL() {
        let alert = UIAlertController(
            title: String(localized: "Download Mirror"),
            message: String(localized: "Optional mirror URL replacing https://dl.google.com/android/repository. Leave empty for official."),
            preferredStyle: .alert
        )
        alert.addTextField {
            $0.placeholder = "https://mirrors.cloud.tencent.com/AndroidSDK"
            $0.text = self.status?.mirrorBaseURL
            $0.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "Save"), style: .default) { [weak self] _ in
            guard let self else { return }
            let raw = alert.textFields?[0].text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            var updated = self.status ?? AndroidStatusResponse(baseReady: false, ndkReady: false, components: [])
            updated.mirrorBaseURL = raw.isEmpty ? nil : raw
            self.status = updated
            self.tableView.reloadSections(IndexSet(integer: Section.signing.rawValue), with: .none)
        })
        present(alert, animated: true)
    }

    private func presentMessage(title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "Close"), style: .default))
        present(alert, animated: true)
    }
}
