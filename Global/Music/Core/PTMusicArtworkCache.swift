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
        let task: Task<UIImage?, Never>
    }

    private let cache = NSCache<NSString, UIImage>()
    private var flights: [String: Flight] = [:]

    private init() {
        cache.countLimit = 80
        cache.totalCostLimit = 32 * 1024 * 1024
    }

    public func image(
        for artwork: Artwork?,
        targetSize: CGSize
    ) async -> UIImage? {
        guard let artwork,
              targetSize.width.isFinite, targetSize.height.isFinite,
              targetSize.width > 0, targetSize.height > 0 else { return nil }

        // Clamp before converting to Int. Artwork requests already use pixel sizes.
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
        // Length-prefix the URL so an arbitrary URL suffix cannot collide with a size.
        let address = url.absoluteString
        let key = "\(address.utf8.count):\(address):\(sizeKey)"

        if let cached = cache.object(forKey: key as NSString) {
            return cached
        }

        if let existing = flights[key] {
            let image = await existing.task.value
            return Task.isCancelled ? nil : image
        }

        let id = UUID()
        let task = Task<UIImage?, Never> { @MainActor [weak self] in
            guard let self else { return nil }
            defer {
                if self.flights[key]?.id == id {
                    self.flights.removeValue(forKey: key)
                }
            }
            guard let data = await Self.loadData(from: url),
                  !Task.isCancelled, self.flights[key]?.id == id,
                  let image = PTImageDownsampler.decode(data: data, targetSize: pixelSize, scale: 1)
            else { return nil }

            // Account for decoded pixels, not the compressed network payload.
            if let bitmap = image.cgImage {
                let (cost, overflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
                if !overflow, cost <= self.cache.totalCostLimit {
                    self.cache.setObject(image, forKey: key as NSString, cost: cost)
                }
            }
            return image
        }
        flights[key] = Flight(id: id, task: task)
        let image = await task.value
        return Task.isCancelled ? nil : image
    }

    public func removeAll() {
        let active = Array(flights.values)
        flights.removeAll()
        for flight in active { flight.task.cancel() }
        cache.removeAllObjects()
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
                return data
            } catch {
                return nil
            }
        }

        // MusicKit may use a custom scheme. Keep synchronous reads off MainActor.
        // Only immutable URL and Data cross the worker boundary.
        let worker = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return nil as Data? }
            return try? Data(contentsOf: url)
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
