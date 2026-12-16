//
//  PTGarageDocuments.swift
//  CrazyDashboard
//
//  EN: Local vehicle-document storage and a small UIKit browser for the garage.
//  ES: Almacenamiento local de documentos del vehículo y un navegador UIKit para el garaje.
//  中文：车辆资料的本地存储与车库资料浏览页面。
//

import UIKit
import UniformTypeIdentifiers
import VisionKit
import PooTools
import SnapKit

nonisolated public enum PTGarageAttachmentKind: String, Codable, Sendable {
    case document
    case scan
}

nonisolated public struct PTGarageAttachment: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let vehicleID: UUID
    public let fileName: String
    public let localFileName: String
    public let kind: PTGarageAttachmentKind
    public let typeIdentifier: String
    public let byteCount: Int
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        vehicleID: UUID,
        fileName: String,
        localFileName: String,
        kind: PTGarageAttachmentKind,
        typeIdentifier: String,
        byteCount: Int,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.vehicleID = vehicleID
        self.fileName = fileName
        self.localFileName = localFileName
        self.kind = kind
        self.typeIdentifier = typeIdentifier
        self.byteCount = byteCount
        self.createdAt = createdAt
    }
}

nonisolated public enum PTGarageAttachmentError: Error, LocalizedError, Equatable, Sendable {
    case fileTooLarge(maximumBytes: Int)
    case emptyFile
    case storageUnavailable
    case attachmentNotFound

    public var errorDescription: String? {
        switch self {
        case let .fileTooLarge(maximumBytes):
            return "资料超过大小限制（\(maximumBytes) bytes）"
        case .emptyFile:
            return "资料文件为空"
        case .storageUnavailable:
            return "本地资料目录不可用"
        case .attachmentNotFound:
            return "找不到资料文件"
        }
    }
}

// EN: Keep binary attachments local; garage profiles and settings retain their existing iCloud path.
// ES: Mantiene los adjuntos binarios en el dispositivo; los perfiles conservan su ruta iCloud existente.
// 中文：二进制资料只保存在本机，车库档案和设置继续沿用现有 iCloud 路径。
@MainActor
public final class PTGarageAttachmentStore {
    public static let shared = PTGarageAttachmentStore()
    public static let maximumFileSize = 20 * 1024 * 1024

    private static let metadataKey = "PTGarageAttachmentStore.v1"
    private let userDefaults: UserDefaults
    private let fileManager: FileManager
    private let storageDirectory: URL
    public private(set) var attachments: [PTGarageAttachment]
    public private(set) var metadataReadable = true
    private var stagingRecoveryTask: Task<Void, Never>?
    public var isRecoveringAttachments: Bool { stagingRecoveryTask != nil }

    public init(
        userDefaults: UserDefaults = .standard,
        fileManager: FileManager = .default,
        storageDirectory: URL? = nil
    ) {
        self.userDefaults = userDefaults
        self.fileManager = fileManager
        self.storageDirectory = storageDirectory
            ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("PTGarageDocuments", isDirectory: true)
        self.attachments = []
        load()
        try? fileManager.createDirectory(at: self.storageDirectory, withIntermediateDirectories: true)
        let directory = self.storageDirectory
        let readable = metadataReadable
        let persistedIDs = Set(attachments.map(\.id))
        stagingRecoveryTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) {
                PTLocalAttachmentStaging.recoverExpired(in: directory, kind: .garageDocument)
                guard readable, !Task.isCancelled else { return [] as [PTGarageAttachment] }
                return PTLocalAttachmentStaging.readJournals(in: directory, kind: .garageDocument, as: PTGarageAttachment.self)
            }
            let entries = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled, let self else { return }
            if self.metadataReadable { self.recoverImports(entries, persistedIDs: persistedIDs) }
            self.stagingRecoveryTask = nil
            // Even an empty recovery scan is a terminal loading state.
            NotificationCenter.default.post(name: PTLocalAttachmentStaging.didRecover, object: self)
        }
    }

    deinit { stagingRecoveryTask?.cancel() }

    public func attachments(for vehicleID: UUID) -> [PTGarageAttachment] {
        attachments
            .filter { $0.vehicleID == vehicleID }
            .sorted { $0.createdAt > $1.createdAt }
    }

    @discardableResult
    public func importData(
        _ data: Data,
        fileName: String,
        vehicleID: UUID,
        kind: PTGarageAttachmentKind = .document,
        typeIdentifier: String? = nil
    ) throws -> PTGarageAttachment {
        guard metadataReadable else { throw PTGarageAttachmentError.storageUnavailable }
        guard !data.isEmpty else { throw PTGarageAttachmentError.emptyFile }
        guard data.count <= Self.maximumFileSize else {
            throw PTGarageAttachmentError.fileTooLarge(maximumBytes: Self.maximumFileSize)
        }
        try ensureStorageDirectory()

        let id = UUID()
        let cleanedName = Self.sanitizedFileName(fileName)
        let localFileName = "\(id.uuidString)-\(cleanedName)"
        let fileURL = storageDirectory.appendingPathComponent(localFileName)
        let record = PTGarageAttachment(
            id: id,
            vehicleID: vehicleID,
            fileName: cleanedName,
            localFileName: localFileName,
            kind: kind,
            typeIdentifier: typeIdentifier
                ?? UTType(filenameExtension: fileURL.pathExtension)?.identifier
                ?? UTType.data.identifier,
            byteCount: data.count
        )
        let staging = PTLocalAttachmentStaging.url(in: storageDirectory, id: id, kind: .garageDocument)
        var ownsStaging = false
        var ownsJournal = false
        defer { if ownsStaging { try? fileManager.removeItem(at: staging) } }
        do {
            try data.write(to: staging, options: .withoutOverwriting)
            ownsStaging = true
            guard try !PTLocalAttachmentStaging.regularFileExists(at: fileURL, manager: fileManager) else {
                throw PTGarageAttachmentError.storageUnavailable
            }
            try PTLocalAttachmentStaging.writeJournal(record, id: id, in: storageDirectory, kind: .garageDocument)
            ownsJournal = true
            try fileManager.moveItem(at: staging, to: fileURL)
            ownsStaging = false
            attachments.append(record)
            persist()
        } catch {
            if ownsJournal {
                try? PTLocalAttachmentStaging.removeJournal(id: id, in: storageDirectory, kind: .garageDocument)
            }
            throw PTGarageAttachmentError.storageUnavailable
        }
        return record
    }

    // The UI uses the cancellable path; retain the original synchronous
    // importData contract for existing callers and fixtures.
    @discardableResult
    public func importDataAsync(
        _ data: Data, fileName: String, vehicleID: UUID,
        kind: PTGarageAttachmentKind = .document, typeIdentifier: String? = nil
    ) async throws -> PTGarageAttachment {
        guard metadataReadable else { throw PTGarageAttachmentError.storageUnavailable }
        guard !data.isEmpty else { throw PTGarageAttachmentError.emptyFile }
        guard data.count <= Self.maximumFileSize else {
            throw PTGarageAttachmentError.fileTooLarge(maximumBytes: Self.maximumFileSize)
        }
        try Task.checkCancellation()
        let id = UUID()
        let name = Self.sanitizedFileName(fileName)
        let localName = "\(id.uuidString)-\(name)"
        let directory = storageDirectory
        let manager = fileManager
        let url = directory.appendingPathComponent(localName)
        let staging = PTLocalAttachmentStaging.url(in: directory, id: id, kind: .garageDocument)
        let record = PTGarageAttachment(
            id: id, vehicleID: vehicleID, fileName: name, localFileName: localName,
            kind: kind, typeIdentifier: typeIdentifier ?? UTType(filenameExtension: url.pathExtension)?.identifier ?? UTType.data.identifier,
            byteCount: data.count
        )
        let worker = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: staging, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication])
        }
        var ownsStaging = false
        var ownsJournal = false
        defer { if ownsStaging { try? manager.removeItem(at: staging) } }
        do {
            try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            ownsStaging = true
            try Task.checkCancellation()
            guard try !PTLocalAttachmentStaging.regularFileExists(at: url, manager: manager) else {
                throw PTGarageAttachmentError.storageUnavailable
            }
            try PTLocalAttachmentStaging.writeJournal(record, id: id, in: directory, kind: .garageDocument)
            ownsJournal = true
            try manager.moveItem(at: staging, to: url)
            ownsStaging = false
        } catch {
            if ownsJournal {
                try? PTLocalAttachmentStaging.removeJournal(id: id, in: directory, kind: .garageDocument)
            }
            throw error
        }
        attachments.append(record)
        persist()
        return record
    }

    public func fileURL(for attachment: PTGarageAttachment) -> URL? {
        guard let stored = attachments.first(where: { $0.id == attachment.id && $0.vehicleID == attachment.vehicleID }),
              stored == attachment,
              attachments.lazy.filter({ $0.id == attachment.id }).prefix(2).count == 1,
              let url = localURL(for: stored) else { return nil }
        guard let attributes = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              attributes.fileSize == stored.byteCount else { return nil }
        return url
    }

    public func delete(_ attachment: PTGarageAttachment) throws {
        guard metadataReadable else { throw PTGarageAttachmentError.storageUnavailable }
        guard let index = attachments.firstIndex(where: { $0.id == attachment.id && $0.vehicleID == attachment.vehicleID }),
              let url = localURL(for: attachments[index]) else {
            throw PTGarageAttachmentError.attachmentNotFound
        }
        let stored = attachments[index]
        guard stored == attachment,
              !attachments.indices.contains(where: { $0 != index && attachments[$0].id == stored.id }) else {
            throw PTGarageAttachmentError.storageUnavailable
        }
        let sharedFile = attachments.indices.contains { $0 != index && attachments[$0].localFileName == stored.localFileName }
        let exists = try PTLocalAttachmentStaging.regularFileExists(at: url, manager: fileManager)
        try PTLocalAttachmentStaging.removeJournal(id: stored.id, in: storageDirectory, kind: .garageDocument)
        if !sharedFile, exists {
            try fileManager.removeItem(at: url)
        }
        attachments.remove(at: index)
        persist()
    }
}

private extension PTGarageAttachmentStore {
    func load() {
        guard let stored = userDefaults.object(forKey: Self.metadataKey) else { return }
        guard let data = stored as? Data,
              let values = try? JSONDecoder().decode([PTGarageAttachment].self, from: data) else {
            metadataReadable = false
            return
        }
        attachments = values
    }

    func localURL(for attachment: PTGarageAttachment) -> URL? {
        let name = attachment.localFileName
        guard !name.contains("/"), !name.contains("\\"),
              name.lowercased().hasPrefix(attachment.id.uuidString.lowercased() + "-") else { return nil }
        let root = storageDirectory.resolvingSymlinksInPath().standardizedFileURL
        let url = root.appendingPathComponent(name, isDirectory: false)
        guard url.resolvingSymlinksInPath().standardizedFileURL.deletingLastPathComponent().path == root.path,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        return url
    }

    func persist() {
        guard metadataReadable, let data = try? JSONEncoder().encode(attachments) else { return }
        userDefaults.set(data, forKey: Self.metadataKey)
    }

    func recoverImports(_ entries: [PTGarageAttachment], persistedIDs: Set<UUID>) {
        var didRecover = false
        for entry in entries {
            guard PTLocalAttachmentStaging.hasJournal(id: entry.id, in: storageDirectory, kind: .garageDocument),
                  entry.localFileName.hasPrefix(entry.id.uuidString + "-"),
                  entry.byteCount > 0, entry.byteCount <= Self.maximumFileSize,
                  let url = localURL(for: entry) else { continue }
            if let existing = attachments.first(where: { $0.id == entry.id }) {
                if existing == entry, persistedIDs.contains(entry.id) {
                    try? PTLocalAttachmentStaging.removeJournal(id: entry.id, in: storageDirectory, kind: .garageDocument)
                }
                continue
            }
            guard !attachments.contains(where: { $0.localFileName == entry.localFileName }),
                  PTLocalAttachmentStaging.matchesFile(url, byteCount: entry.byteCount) else { continue }
            attachments.append(entry)
            didRecover = true
        }
        if didRecover {
            persist()
        }
    }

    func ensureStorageDirectory() throws {
        do {
            try fileManager.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        } catch {
            throw PTGarageAttachmentError.storageUnavailable
        }
    }

    static func sanitizedFileName(_ value: String) -> String {
        let name = value
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: "\\", with: "-")
        return String((name.isEmpty ? "vehicle-document" : name).prefix(120))
    }
}

// EN: The screen deliberately offers import and camera scan, while sharing only the selected local file.
// ES: La pantalla ofrece importación y escaneo, y solo comparte el archivo local elegido.
// 中文：页面提供导入和相机扫描，只分享用户选中的本地文件。
@MainActor
final class PTGarageDocumentsViewController: PTMotoBaseViewController,
                                              UIDocumentPickerDelegate,
                                              VNDocumentCameraViewControllerDelegate,
                                              UITableViewDelegate {
    private let vehicleID: UUID
    private let store: PTGarageAttachmentStore
    private let tableView = UITableView(frame: .zero, style: .insetGrouped)
    private let emptyStateView = PTOrdinaryContentStateView(plainAction: true)
    private var rows: [PTGarageAttachment] = []
    private var rowsByID: [UUID: PTGarageAttachment] = [:]
    private lazy var dataSource = UITableViewDiffableDataSource<Int, UUID>(tableView: tableView) { [weak self] table, path, id in
        guard let self, let attachment = self.rowsByID[id] else { return nil }
        return self.makeCell(table, indexPath: path, attachment: attachment)
    }
    private var importTask: Task<Void, Never>?
    private var importGeneration: UInt64 = 0
    private var acceptingPickerResults = false
    private weak var activeDocumentPicker: UIDocumentPickerViewController?
    private weak var activeScanner: VNDocumentCameraViewController?
    private var pendingImportError: String?
    private var pickerTransitionTask: Task<Void, Never>?
    private var pickerTransitionID: UUID?
    private var navigationTopConstraint: Constraint?
    private var lastNavigationTopInset: CGFloat?

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        // Presenting the document picker or scanner is not leaving this owner.
        if isMovingFromParent || isBeingDismissed || navigationController?.isBeingDismissed == true {
            acceptingPickerResults = false
            activeDocumentPicker = nil
            activeScanner = nil
            pendingImportError = nil
            pickerTransitionID = nil
            pickerTransitionTask?.cancel()
            pickerTransitionTask = nil
            cancelImport()
        }
    }

    @MainActor deinit {
        importTask?.cancel()
        pickerTransitionTask?.cancel()
    }

    private var ownsVisiblePresentation: Bool {
        acceptingPickerResults && navigationController?.topViewController === self &&
        viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive &&
        presentedViewController == nil
    }

    private func cancelImport() {
        importGeneration &+= 1
        importTask?.cancel()
        importTask = nil
    }

    lazy var addButton:PTBaseButton = {
        let view = PTBaseButton(type: .custom)
        view.setImage(UIImage(.plus.circle).withTintColor(.white, renderingMode: .alwaysOriginal), for: .normal)
        view.bounds = .init(origin: .zero, size: .init(width: PTAppBaseConfig.share.navBarButtonSize, height: PTAppBaseConfig.share.navBarButtonSize))
        view.addActionHandlers(handler: { [weak self] _ in
            self?.showAddMenu()
        })
        view.accessibilityLabel = PTDashboardConfig.languageFunc(text: "garage_document_import")
        return view
    }()
    
    init(vehicleID: UUID, store: PTGarageAttachmentStore? = nil) {
        self.vehicleID = vehicleID
        self.store = store ?? PTGarageAttachmentStore.shared
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        pt_Title = PTDashboardConfig.languageFunc(text: "garage_documents")
        PTOrdinaryPageTheme.apply(to: view)
        tableView.backgroundColor = .clear
        tableView.delegate = self
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 64
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "PTGarageAttachmentCell")
        emptyStateView.accessibilityIdentifier = "garageDocuments.emptyState"
        tableView.backgroundView = emptyStateView
        _ = dataSource
        var initial = NSDiffableDataSourceSnapshot<Int, UUID>()
        initial.appendSections([0])
        dataSource.apply(initial, animatingDifferences: false)
        view.addSubview(tableView)
        tableView.snp.makeConstraints { make in
            make.left.right.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
            navigationTopConstraint = make.top.equalToSuperview().inset(CGFloat.kNavBarHeight_Total).constraint
        }
        NotificationCenter.default.addObserver(self, selector: #selector(attachmentsRecovered(_:)),
            name: PTLocalAttachmentStaging.didRecover, object: nil)
        refreshRows()
    }

    @objc private func attachmentsRecovered(_ notification: Notification) {
        guard notification.object as AnyObject? === store, acceptingPickerResults else { return }
        refreshRows()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        PTOrdinaryPageTheme.apply(to: view)
        acceptingPickerResults = true
        refreshRows()
        setCustomRightButtons(buttons: [addButton], buttonSpacing: CGFloat.GlobalItemSpacing)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showPendingImportError()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let navigationController,
              let inset = PTNavigationBarManager.shared.measuredNavigationTopInset(in: view, navigationController: navigationController),
              lastNavigationTopInset.map({ abs($0 - inset) > 0.5 }) ?? true else { return }
        lastNavigationTopInset = inset
        navigationTopConstraint?.update(inset: inset)
    }

    private func makeCell(_ tableView: UITableView, indexPath: IndexPath,
                          attachment: PTGarageAttachment) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "PTGarageAttachmentCell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = attachment.fileName
        content.secondaryText = "\(attachment.kind.rawValue) · \(Self.byteText(attachment.byteCount))"
        content.textProperties.color = PTOrdinaryPageTheme.primaryText
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.color = PTOrdinaryPageTheme.secondaryText
        content.secondaryTextProperties.numberOfLines = 0
        content.image = UIImage(systemName: attachment.kind == .scan ? "doc.text.viewfinder" : "doc.fill")
        content.imageProperties.tintColor = PTDashboardConfig.shared.appMainColor
        cell.contentConfiguration = content
        cell.backgroundColor = .clear
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard ownsVisiblePresentation, let id = dataSource.itemIdentifier(for: indexPath),
              let attachment = rowsByID[id] else { return }
        guard let url = store.fileURL(for: attachment) else {
            showMessage(PTDashboardConfig.languageFunc(text: "garage_document_failed"))
            return
        }
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = tableView
            popover.sourceRect = tableView.rectForRow(at: indexPath)
        }
        present(controller, animated: true)
    }

    func tableView(_ tableView: UITableView,
                   trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard let id = dataSource.itemIdentifier(for: indexPath), let attachment = rowsByID[id] else { return nil }
        let action = UIContextualAction(style: .destructive,
                                        title: PTDashboardConfig.languageFunc(text: "garage_document_delete")) {
            [weak self] _, _, completion in
            guard let self, self.ownsVisiblePresentation, self.rowsByID[id] == attachment else {
                completion(false)
                return
            }
            do {
                try self.store.delete(attachment)
                self.refreshRows()
                completion(true)
            } catch {
                self.showMessage(error.localizedDescription)
                completion(false)
            }
        }
        return UISwipeActionsConfiguration(actions: [action])
    }

    @objc private func showAddMenu() {
        guard ownsVisiblePresentation, importTask == nil, activeDocumentPicker == nil,
              activeScanner == nil, pickerTransitionTask == nil else { return }
        guard store.metadataReadable else {
            showMessage(PTGarageAttachmentError.storageUnavailable.localizedDescription)
            return
        }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "garage_documents"),
            message: nil,
            preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "garage_document_import"),
            style: .default
        ) { [weak self, weak alert] _ in
            self?.afterAddMenuDismisses(alert, scan: false)
        })
        if VNDocumentCameraViewController.isSupported {
            alert.addAction(UIAlertAction(
                title: PTDashboardConfig.languageFunc(text: "garage_document_scan"),
                style: .default
            ) { [weak self, weak alert] _ in
                self?.afterAddMenuDismisses(alert, scan: true)
            })
        }
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_cancel"),
            style: .cancel
        ))
        if let popover = alert.popoverPresentationController {
            popover.sourceView = addButton.window != nil ? addButton : view
            popover.sourceRect = addButton.window != nil ? addButton.bounds : CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
        }
        present(alert, animated: true)
    }

    private func afterAddMenuDismisses(_ menu: UIAlertController?, scan: Bool) {
        guard acceptingPickerResults, pickerTransitionTask == nil else { return }
        let id = UUID()
        pickerTransitionID = id
        pickerTransitionTask = Task { @MainActor [weak self, weak menu] in
            defer {
                if self?.pickerTransitionID == id {
                    self?.pickerTransitionID = nil
                    self?.pickerTransitionTask = nil
                }
            }
            for _ in 0..<40 {
                guard !Task.isCancelled, self?.pickerTransitionID == id,
                      self?.acceptingPickerResults == true,
                      self?.navigationController?.topViewController === self else { return }
                guard let presented = self?.presentedViewController else {
                    if scan { self?.presentDocumentScanner() }
                    else { self?.presentDocumentPicker() }
                    return
                }
                guard presented === menu else { return }
                do { try await Task.sleep(nanoseconds: 25_000_000) }
                catch { return }
            }
        }
    }

    private func presentDocumentPicker() {
        guard ownsVisiblePresentation, navigationController?.topViewController === self,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              activeDocumentPicker == nil, activeScanner == nil, importTask == nil else { return }
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.pdf, .image, .data],
            asCopy: true
        )
        picker.delegate = self
        picker.allowsMultipleSelection = false
        activeDocumentPicker = picker
        present(picker, animated: true)
    }

    private func presentDocumentScanner() {
        guard ownsVisiblePresentation, navigationController?.topViewController === self,
              viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive,
              activeDocumentPicker == nil, activeScanner == nil, importTask == nil else { return }
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = self
        activeScanner = scanner
        present(scanner, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController,
                        didPickDocumentsAt urls: [URL]) {
        guard activeDocumentPicker === controller else { return }
        activeDocumentPicker = nil
        guard acceptingPickerResults, importTask == nil, let url = urls.first else { return }
        beginImport(url: url, fileName: url.lastPathComponent, kind: .document,
                    typeIdentifier: UTType(filenameExtension: url.pathExtension)?.identifier,
                    removeTemporaryFile: false)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        if activeDocumentPicker === controller { activeDocumentPicker = nil }
    }

    private func beginImport(url: URL, fileName: String, kind: PTGarageAttachmentKind,
                             typeIdentifier: String?, removeTemporaryFile: Bool) {
        guard acceptingPickerResults else {
            if removeTemporaryFile { try? FileManager.default.removeItem(at: url) }
            return
        }
        cancelImport()
        let generation = importGeneration
        let maximumBytes = PTGarageAttachmentStore.maximumFileSize
        let store = self.store
        let vehicleID = self.vehicleID
        importTask = Task { @MainActor [weak self] in
            let metrics = PTOrdinaryPerformanceMetrics.shared
            let measurement = metrics.begin(.garageImport)
            defer { metrics.end(measurement) }
            defer {
                if removeTemporaryFile { try? FileManager.default.removeItem(at: url) }
                if self?.importGeneration == generation { self?.importTask = nil }
            }
            do {
                let worker = Task.detached(priority: .utility) {
                    let didAccess = url.startAccessingSecurityScopedResource()
                    defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
                    return try Self.readBoundedDocument(at: url, maximumBytes: maximumBytes)
                }
                let data = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                guard self?.importGeneration == generation else { return }
                _ = try await store.importDataAsync(data, fileName: fileName, vehicleID: vehicleID,
                                                    kind: kind, typeIdentifier: typeIdentifier)
                guard !Task.isCancelled, let self, self.importGeneration == generation else { return }
                self.refreshRows()
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.importGeneration == generation,
                      self.acceptingPickerResults else { return }
                self.pendingImportError = error.localizedDescription
                self.showPendingImportError()
            }
        }
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                      didFinishWith scan: VNDocumentCameraScan) {
        guard activeScanner === controller else { return }
        activeScanner = nil
        guard acceptingPickerResults, scan.pageCount > 0 else { controller.dismiss(animated: true); return }
        let generation = importGeneration
        let temporaryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("GarageScan-\(UUID().uuidString).pdf")
        do {
            // Render pages directly into a temporary PDF instead of retaining
            // the entire PDF plus all page images in memory. VisionKit/UIImage
            // remain on the UI actor; the bounded file read/write is off-main.
            let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 612, height: 792))
            try renderer.writePDF(to: temporaryURL) { context in
                for index in 0..<scan.pageCount {
                    autoreleasepool {
                        let image = scan.imageOfPage(at: index)
                        context.beginPage()
                        guard image.size.width > 0, image.size.height > 0 else { return }
                        let pageRect = CGRect(x: 24, y: 24, width: 564, height: 744)
                        let scale = min(pageRect.width / image.size.width, pageRect.height / image.size.height)
                        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                        image.draw(in: CGRect(x: pageRect.midX - size.width / 2, y: pageRect.midY - size.height / 2,
                                              width: size.width, height: size.height))
                    }
                }
            }
            controller.dismiss(animated: true) { [weak self] in
                guard let self, self.acceptingPickerResults, self.importGeneration == generation,
                      self.navigationController?.topViewController === self,
                      self.activeDocumentPicker == nil, self.activeScanner == nil,
                      self.viewIfLoaded?.window != nil else {
                    try? FileManager.default.removeItem(at: temporaryURL)
                    return
                }
                self.beginImport(url: temporaryURL, fileName: "Vehicle-Scan-\(Self.fileDate()).pdf",
                                 kind: .scan, typeIdentifier: UTType.pdf.identifier, removeTemporaryFile: true)
            }
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            let message = error.localizedDescription
            controller.dismiss(animated: true) { [weak self] in self?.showMessage(message) }
        }
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        guard activeScanner === controller else { return }
        activeScanner = nil
        controller.dismiss(animated: true)
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                      didFailWithError error: Error) {
        guard activeScanner === controller else { return }
        activeScanner = nil
        let message = error.localizedDescription
        controller.dismiss(animated: true) { [weak self] in self?.showMessage(message) }
    }
}

private extension PTGarageDocumentsViewController {
    static func byteText(_ value: Int) -> String {
        if value >= 1_048_576 { return String(format: "%.1f MB", Double(value) / 1_048_576) }
        return String(format: "%.1f KB", Double(value) / 1_024)
    }

    static func fileDate() -> String {
        let formatter = ISO8601DateFormatter()
        return formatter.string(from: Date()).replacingOccurrences(of: ":", with: "-")
    }

    func showPendingImportError() {
        guard ownsVisiblePresentation, let message = pendingImportError else { return }
        pendingImportError = nil
        showMessage(message)
    }

    func showMessage(_ message: String) {
        guard ownsVisiblePresentation else { return }
        let alert = UIAlertController(
            title: PTDashboardConfig.languageFunc(text: "alert_title"),
            message: message,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(
            title: PTDashboardConfig.languageFunc(text: "button_confirm"),
            style: .default
        ))
        present(alert, animated: true)
    }

    // EN: Keep the empty state in the table background so it never becomes a fake attachment row.
    // ES: Mantiene el estado vacío en el fondo de la tabla para no convertirlo en una fila falsa.
    // 中文：将空状态放在表格背景中，避免它被误认为资料行。
    func refreshRows() {
        var seen = Set<UUID>()
        let updated = store.attachments(for: vehicleID).filter { seen.insert($0.id).inserted }
        if updated != rows {
            let previous = rowsByID
            rows = updated
            rowsByID = Dictionary(uniqueKeysWithValues: updated.map { ($0.id, $0) })
            var snapshot = NSDiffableDataSourceSnapshot<Int, UUID>()
            snapshot.appendSections([0])
            snapshot.appendItems(updated.map(\.id), toSection: 0)
            snapshot.reconfigureItems(updated.filter { previous[$0.id] != nil && previous[$0.id] != $0 }.map(\.id))
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        if !rows.isEmpty {
            emptyStateView.render(message: nil, showsRetry: false, showsLoading: false)
        } else if !store.metadataReadable {
            emptyStateView.render(message: PTGarageAttachmentError.storageUnavailable.localizedDescription,
                                  showsRetry: false, showsLoading: false)
        } else if store.isRecoveringAttachments {
            emptyStateView.render(message: PTDashboardConfig.languageFunc(text: "alert_loading"),
                                  showsRetry: false, showsLoading: true, showsSkeleton: true)
        } else {
            emptyStateView.render(message: PTDashboardConfig.languageFunc(text: "garage_document_empty"),
                                  showsRetry: false, showsLoading: false)
        }
    }

    nonisolated static func readBoundedDocument(at url: URL, maximumBytes: Int) throws -> Data {
        guard maximumBytes > 0 else { throw PTGarageAttachmentError.storageUnavailable }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw PTGarageAttachmentError.storageUnavailable }
        if let size = values.fileSize, size > maximumBytes {
            throw PTGarageAttachmentError.fileTooLarge(maximumBytes: maximumBytes)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            try Task.checkCancellation()
            // Read at most one byte beyond the accepted limit even if a provider
            // replaces or grows the file after the initial size check.
            let remaining = maximumBytes - data.count
            let chunk = try handle.read(upToCount: remaining < 65_536 ? remaining + 1 : 65_536) ?? Data()
            if chunk.isEmpty { break }
            guard chunk.count <= remaining else {
                throw PTGarageAttachmentError.fileTooLarge(maximumBytes: maximumBytes)
            }
            data.append(chunk)
        }
        guard !data.isEmpty else { throw PTGarageAttachmentError.emptyFile }
        return data
    }
}
