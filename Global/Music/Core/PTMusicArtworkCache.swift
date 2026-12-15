//
//  PTMusicArtworkCache.swift
//  CrazyDashboard
//

import Foundation
import UIKit
import MusicKit
import PooTools

@MainActor
public final class PTMusicArtworkCache {

    public static let shared = PTMusicArtworkCache()

    private struct Flight {
        let id: UUID
        let url: URL
        let pixelSize: CGSize?
        var waiters: [UUID: CheckedContinuation<UIImage?, Never>]
    }

    private let cache = NSCache<NSString, UIImage>()
    private let maximumActive = 4
    private let maximumPending = 64
    private var flights: [String: Flight] = [:]
    private var pending: [String] = []
    // Cancelled active work still occupies its slot until the worker returns.
    private var active: [UUID: Task<Void, Never>] = [:]
    private var memoryWarningObserver: NSObjectProtocol?

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.removeAll() }
        }
    }

    public func image(
        for artwork: Artwork?,
        targetSize: CGSize
    ) async -> UIImage? {
        guard let artwork,
              targetSize.width.isFinite, targetSize.height.isFinite,
              targetSize.width > 0, targetSize.height > 0 else { return nil }

        let width = Int(min(4096, targetSize.width.rounded(.up)))
        let height = Int(min(4096, targetSize.height.rounded(.up)))
        guard let url = artwork.url(width: width, height: height) else { return nil }
        return await image(from: url, pixelSize: CGSize(width: CGFloat(width), height: CGFloat(height)))
    }

    public func image(from url: URL) async -> UIImage? {
        await image(from: url, pixelSize: nil)
    }

    private func image(from url: URL, pixelSize: CGSize?) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let sizeKey = pixelSize.map { "\($0.width)x\($0.height)" } ?? "original"
        let address = url.absoluteString
        let key = "\(address.utf8.count):\(address):\(sizeKey)"
        if let cached = cache.object(forKey: key as NSString) { return cached }

        let waiterID = UUID()
        let image = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                guard !Task.isCancelled else { continuation.resume(returning: nil); return }
                if let cached = cache.object(forKey: key as NSString) {
                    continuation.resume(returning: cached)
                    return
                }
                if var flight = flights[key] {
                    guard flight.waiters.count < 64 else { continuation.resume(returning: nil); return }
                    flight.waiters[waiterID] = continuation
                    flights[key] = flight
                } else {
                    guard pending.count < maximumPending else {
                        continuation.resume(returning: nil)
                        return
                    }
                    flights[key] = Flight(id: UUID(), url: url, pixelSize: pixelSize,
                                          waiters: [waiterID: continuation])
                    pending.append(key)
                    drain()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelWaiter(waiterID, key: key)
            }
        }
        return Task.isCancelled ? nil : image
    }

    private func drain() {
        while active.count < maximumActive, !pending.isEmpty {
            let key = pending.removeFirst()
            guard let flight = flights[key], !flight.waiters.isEmpty else { continue }
            let id = flight.id
            let url = flight.url
            let pixelSize = flight.pixelSize
            active[id] = Task { @MainActor [weak self] in
                let bitmap = await Self.loadBitmap(from: url, pixelSize: pixelSize)
                self?.finish(key: key, id: id, bitmap: bitmap)
            }
        }
    }

    private func cancelWaiter(_ waiterID: UUID, key: String) {
        guard var flight = flights[key],
              let continuation = flight.waiters.removeValue(forKey: waiterID) else { return }
        if flight.waiters.isEmpty {
            flights.removeValue(forKey: key)
            pending.removeAll { $0 == key }
            active[flight.id]?.cancel()
        } else {
            flights[key] = flight
        }
        continuation.resume(returning: nil)
        drain()
    }

    private func finish(key: String, id: UUID, bitmap: CGImage?) {
        active.removeValue(forKey: id)
        defer { drain() }
        guard let flight = flights[key], flight.id == id else { return }
        flights.removeValue(forKey: key)
        let image = bitmap.map { UIImage(cgImage: $0, scale: 1, orientation: .up) }
        if let image, let bitmap {
            let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
            if !overflow, cost <= cache.totalCostLimit {
                cache.setObject(image, forKey: key as NSString, cost: cost)
            }
        }
        for waiter in flight.waiters.values { waiter.resume(returning: image) }
    }

    public func removeAll() {
        let abandoned = Array(flights.values)
        flights.removeAll()
        pending.removeAll()
        for task in active.values { task.cancel() }
        cache.removeAllObjects()
        for flight in abandoned {
            for waiter in flight.waiters.values { waiter.resume(returning: nil) }
        }
    }

    private nonisolated static func loadBitmap(from url: URL, pixelSize: CGSize?) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let worker = Task.detached(priority: .utility) {
            guard !Task.isCancelled, let data = await Self.loadData(from: url),
                  !Task.isCancelled else { return nil as CGImage? }
            // PTools returns a UIImage; only its immutable CoreGraphics bitmap
            // crosses the worker boundary, not a UIKit object or view.
            return PTImageDownsampler.decode(data: data, targetSize: pixelSize, scale: 1)?.cgImage
        }
        return await withTaskCancellationHandler {
            let result = await worker.value
            return Task.isCancelled ? nil : result
        } onCancel: {
            worker.cancel()
        }
    }

    private nonisolated static func loadData(from url: URL) async -> Data? {
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" {
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse,
                   !(200...299).contains(http.statusCode) {
                    return nil
                }
                return data.count <= 16 * 1024 * 1024 ? data : nil
            } catch {
                return nil
            }
        }

        // Called only from the bounded utility worker; custom MusicKit
        // schemes may not support URLSession. Synchronous reads cannot be
        // physically interrupted, so retain their active slot until return.
        guard !Task.isCancelled,
              let data = try? Data(contentsOf: url),
              data.count <= 16 * 1024 * 1024 else { return nil }
        return data
    }
}
