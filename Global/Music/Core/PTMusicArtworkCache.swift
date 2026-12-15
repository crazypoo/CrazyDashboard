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
            await Self.loadData(from: url)
        }
        let data = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, let data else { return nil }
        // The existing cache owns the network flight; the shared executor
        // separately bounds physical ImageIO work across ordinary screens.
        return await PTOrdinaryBitmapExecutor.shared.decode {
            PTImageDownsampler.decode(data: data, targetSize: pixelSize, scale: 1)?.cgImage
        }
    }

    private nonisolated static func loadData(from url: URL) async -> Data? {
        let maximumBytes = 16 * 1024 * 1024
        let scheme = url.scheme?.lowercased()
        if scheme == "http" || scheme == "https" {
            do {
                let (bytes, response) = try await URLSession.shared.bytes(from: url)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      response.expectedContentLength <= Int64(maximumBytes) else {
                    bytes.task.cancel()
                    return nil
                }
                var data = Data()
                if response.expectedContentLength > 0 {
                    data.reserveCapacity(Int(response.expectedContentLength))
                }
                do {
                    for try await byte in bytes {
                        try Task.checkCancellation()
                        guard data.count < maximumBytes else {
                            bytes.task.cancel()
                            return nil
                        }
                        data.append(byte)
                    }
                } catch {
                    bytes.task.cancel()
                    return nil
                }
                return Task.isCancelled ? nil : data
            } catch {
                return nil
            }
        }

        if url.isFileURL {
            // FileHandle bounds the read even if the source grows after
            // the metadata check. Do not map an untrusted whole file.
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let count = values.fileSize,
                  count > 0, count <= maximumBytes,
                  let handle = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? handle.close() }
            var data = Data()
            do {
                while !Task.isCancelled {
                    guard let chunk = try handle.read(upToCount: min(64 * 1024, maximumBytes - data.count + 1)),
                          !chunk.isEmpty else { return data }
                    guard chunk.count <= maximumBytes - data.count else { return nil }
                    data.append(chunk)
                }
            } catch { return nil }
            return nil
        }

        // Preserve MusicKit/custom scheme compatibility. This native
        // synchronous API exposes no incremental byte limit/cancellation.
        guard !Task.isCancelled, let data = try? Data(contentsOf: url),
              !Task.isCancelled, data.count <= maximumBytes else { return nil }
        return data
    }
}
