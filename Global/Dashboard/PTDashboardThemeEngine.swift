//
//  PTDashboardThemeEngine.swift
//  CrazyDashboard
//
//  EN: Main-actor theme coordinator with bounded artwork-token caching.
//  ES: Coordinador de temas en el actor principal con caché acotada de tokens.
//  中文：主线程主题协调器与有界封面令牌缓存。
//

import Foundation
import UIKit
import CryptoKit

@MainActor
public final class PTDashboardThemeCache {
    private final class Box: NSObject {
        let palette: PTArtworkColorPalette

        init(palette: PTArtworkColorPalette) {
            self.palette = palette
        }
    }

    private let cache = NSCache<NSString, Box>()

    public init() {
        cache.countLimit = 24
        cache.totalCostLimit = 24 * 1024
    }

    public func palette(for key: String) -> PTArtworkColorPalette? {
        cache.object(forKey: key as NSString)?.palette
    }

    public func insert(_ palette: PTArtworkColorPalette, for key: String) {
        cache.setObject(Box(palette: palette), forKey: key as NSString)
    }

    public func removeAll() {
        cache.removeAllObjects()
    }
}

@MainActor
public final class PTDashboardThemeEngine {
    public static let shared = PTDashboardThemeEngine()
    public static let didChange = Notification.Name("PTDashboardThemeEngine.didChange")

    public private(set) var tokens: PTDashboardThemeTokens = .fallback
    public var onChange: ((PTDashboardThemeTokens) -> Void)?

    private let cache = PTDashboardThemeCache()
    private var currentPalette: PTArtworkColorPalette?
    private var currentContext: PTDashboardContext = .parked
    private var currentArtworkKey = ""
    private var lastArtworkData: Data?
    private var extractionTask: Task<Void, Never>?
    private var extractionGeneration: UInt64 = 0
    private var extractionAttempts = 0
    private weak var lastArtworkImage: UIImage?
    private var lastTrackIdentifier: String?
    private var contextObserver: NSObjectProtocol?
    private var owners = PTDashboardEngineOwners()
    private var observerGeneration: UInt64 = 0

    internal init() {}

    // EN: Dashboard and Twin pages share one observer so theme changes never duplicate work.
    // ES: El tablero y Twin comparten un observador para no duplicar trabajo al cambiar el tema.
    // 中文：Dashboard 与 Twin 页面共享一个观察者，避免主题变化时重复计算。
    public func acquire(owner: UUID) {
        guard owners.insert(owner) else { return }
        startForCurrentOwners()
    }

    public func release(owner: UUID) {
        guard owners.remove(owner) else { return }
        stopIfUnowned()
    }

    public func start() {
        owners.acquireLegacy()
        startForCurrentOwners()
    }

    public func stop() {
        guard owners.releaseLegacy() else { return }
        stopIfUnowned()
    }

    private func startForCurrentOwners() {
        guard owners.count == 1 else {
            update(context: PTDashboardContextEngine.shared.snapshot.primaryContext)
            return
        }
        observerGeneration &+= 1
        let generation = observerGeneration

        contextObserver = NotificationCenter.default.addObserver(
            forName: PTDashboardContextEngine.didChange,
            object: PTDashboardContextEngine.shared,
            queue: .main
        ) { [weak self] notification in
            guard let snapshot = notification.userInfo?["snapshot"] as? PTDashboardContextSnapshot else { return }
            Task { @MainActor [weak self] in
                guard let self, self.observerGeneration == generation,
                      self.owners.count > 0 else { return }
                self.update(context: snapshot.primaryContext)
            }
        }
        update(context: PTDashboardContextEngine.shared.snapshot.primaryContext)
    }

    private func stopIfUnowned() {
        guard owners.count == 0 else { return }
        observerGeneration &+= 1
        if let contextObserver {
            NotificationCenter.default.removeObserver(contextObserver)
            self.contextObserver = nil
        }
    }

    public func setEnabled(_ enabled: Bool) {
        PTMotoUserDefaultStruct.PTDashboardArtworkThemeEnabled = enabled
        invalidateExtraction()
        extractionAttempts = 0
        guard enabled else {
            currentPalette = nil
            publish()
            return
        }

        guard let lastArtworkData, let track = lastTrackIdentifier, !track.isEmpty else {
            currentPalette = nil
            publish()
            return
        }
        if let cached = cache.palette(for: currentArtworkKey) {
            currentPalette = cached
            publish()
        } else {
            beginExtraction(data: lastArtworkData, key: currentArtworkKey)
        }
    }

    // EN: A missing or permission-limited artwork is a normal fallback, not an error state.
    // ES: Una portada ausente o limitada por permisos es un fallback normal, no un error.
    // 中文：封面缺失或权限受限属于正常回退，不当作错误状态。
    public func updateArtwork(_ image: UIImage?, trackIdentifier: String) {
        // The same immutable UIImage instance needs neither another encode nor cancellation.
        if lastTrackIdentifier == trackIdentifier,
           (image != nil && lastArtworkImage === image || image == nil && lastArtworkData == nil) {
            retryCurrentArtworkIfNeeded()
            return
        }
        lastArtworkImage = image
        lastTrackIdentifier = trackIdentifier
        let imageData = image.flatMap { Self.paletteData($0) }
        let artworkKey = imageData.map {
            "\(trackIdentifier)|\(SHA256.hash(data: $0))"
        } ?? "\(trackIdentifier)|no-artwork"
        guard currentArtworkKey != artworkKey else {
            retryCurrentArtworkIfNeeded()
            return
        }
        invalidateExtraction()
        extractionAttempts = 0
        currentArtworkKey = artworkKey
        lastArtworkData = imageData
        currentPalette = nil

        guard PTMotoUserDefaultStruct.PTDashboardArtworkThemeEnabled,
              let data = lastArtworkData,
              !trackIdentifier.isEmpty else {
            publish()
            return
        }

        if let cached = cache.palette(for: artworkKey) {
            currentPalette = cached
            publish()
            return
        }
        publish()
        beginExtraction(data: data, key: artworkKey)
    }

    // The extractor samples 24 pixels; a bounded 48-point input avoids encoding full-size artwork.
    private static func paletteData(_ image: UIImage) -> Data? {
        let size = image.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return nil }
        let ratio = min(1, 48 / max(size.width, size.height))
        let target = CGSize(width: max(1, (size.width * ratio).rounded()), height: max(1, (size.height * ratio).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).pngData { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }

    private func retryCurrentArtworkIfNeeded() {
        guard PTMotoUserDefaultStruct.PTDashboardArtworkThemeEnabled,
              extractionTask == nil, currentPalette == nil,
              extractionAttempts < 2, let data = lastArtworkData,
              let track = lastTrackIdentifier, !track.isEmpty else { return }
        beginExtraction(data: data, key: currentArtworkKey)
    }

    private func invalidateExtraction() {
        extractionGeneration &+= 1
        extractionTask?.cancel()
        extractionTask = nil
    }

    internal func waitForPendingArtwork() async {
        await extractionTask?.value
    }

    public func update(context: PTDashboardContext) {
        guard currentContext != context else { return }
        currentContext = context
        publish()
    }

    private func beginExtraction(data: Data, key: String) {
        extractionAttempts += 1
        extractionGeneration &+= 1
        let generation = extractionGeneration
        let extractionKey = key
        extractionTask = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) {
                guard !Task.isCancelled else { return nil as PTArtworkColorPalette? }
                return PTDashboardArtworkColorExtractor.extract(from: data)
            }
            let palette = await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }

            guard let self,
                  !Task.isCancelled,
                  self.extractionGeneration == generation,
                  PTMotoUserDefaultStruct.PTDashboardArtworkThemeEnabled,
                  self.currentArtworkKey == extractionKey else {
                return
            }
            self.extractionTask = nil
            if let palette {
                self.cache.insert(palette, for: extractionKey)
            }
            self.currentPalette = palette
            self.publish()
        }
    }

    private func publish() {
        let next = PTDashboardThemeResolver.resolve(
            palette: currentPalette,
            enabled: PTMotoUserDefaultStruct.PTDashboardArtworkThemeEnabled,
            context: currentContext
        )
        guard next != tokens else { return }
        tokens = next
        onChange?(next)
        NotificationCenter.default.post(
            name: Self.didChange,
            object: self,
            userInfo: ["tokens": next]
        )
    }

    deinit {
        extractionTask?.cancel()
        if let contextObserver {
            NotificationCenter.default.removeObserver(contextObserver)
        }
    }
}
