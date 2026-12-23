import Foundation

/// Runs reproducible end-to-end latency and throughput benchmarks across `HotIndex`,
/// `SQLiteDatabase` (WAL + FTS5 + faceted filters), `ClipJetStore`, and `BlobStore`.
public enum BenchmarkRunner {
    /// Executes the ClipJetCore benchmark suite against a synthetic mixed-language dataset.
    /// - Parameters:
    ///   - datasetSize: Total number of seeded items (defaults to `10_000`).
    ///   - tempDirectory: Optional caller-managed directory; when `nil`, a temp folder is created and removed on exit.
    /// - Returns: Structured `BenchmarkReport` with P50/P95/P99/mean latencies and disk usage.
    public static func run(datasetSize: Int = 10_000, tempDirectory: URL? = nil) throws -> BenchmarkReport {
        let targetSize = max(100, datasetSize)
        let ownsTempDirectory = (tempDirectory == nil)
        let workDir = tempDirectory ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("ClipJetBenchmark-\(UUID().uuidString)", isDirectory: true)

        if ownsTempDirectory {
            try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
        }
        defer {
            if ownsTempDirectory {
                try? FileManager.default.removeItem(at: workDir)
            }
        }

        let store = try ClipJetStore(
            storageDirectory: workDir,
            hotIndexCapacity: 5_000,
            asynchronousPersistence: false
        )

        var metrics: [BenchmarkMetric] = []

        // 1. Batch SQLite WAL ingest (amortized per item)
        let syntheticBatch = ClipJetStore.makeSyntheticBatch(count: targetSize, startingIndex: 0)
        let ingestStart = DispatchTime.now().uptimeNanoseconds
        try store.database.upsertBatch(syntheticBatch)
        let ingestEnd = DispatchTime.now().uptimeNanoseconds
        let ingestTotalMs = Double(ingestEnd - ingestStart) / 1_000_000.0
        let perItemMs = ingestTotalMs / Double(targetSize)
        let ingestOps = ingestTotalMs > 0 ? (Double(targetSize) / (ingestTotalMs / 1000.0)) : 0
        metrics.append(BenchmarkMetric(
            name: "Batch SQLite WAL ingest (per item)",
            iterations: targetSize,
            p50Ms: perItemMs,
            p95Ms: perItemMs,
            p99Ms: perItemMs,
            meanMs: perItemMs,
            opsPerSecond: ingestOps
        ))

        // Build an isolated HotIndex mirroring ClipJetStore's resident capacity for direct HotIndex timings.
        let hotIndex = HotIndex(capacity: 5_000)
        hotIndex.replaceAll(store.database.fetchHydrationItems(limit: 5_000))
        hotIndex.setAllPinnedLoaded(true)

        // 2. Single capture + dedup bump
        let existingSample = syntheticBatch[targetSize / 2]
        let existingPayload = CapturedPayload(
            plainText: existingSample.fullText,
            sourceBundleID: existingSample.item.sourceBundleID,
            sourceAppName: existingSample.item.sourceAppName,
            copiedAt: Date()
        )
        metrics.append(measure(name: "Single capture + dedup bump", iterations: 120) { iteration in
            if iteration % 2 == 0 {
                var bumped = existingPayload
                bumped.copiedAt = Date()
                _ = try? store.capture(bumped, appendToStackIfEnabled: false)
            } else {
                let fresh = CapturedPayload(
                    plainText: "Bench fresh capture \(iteration) — 实时剪贴板基准写入测试",
                    sourceBundleID: "com.apple.dt.Xcode",
                    sourceAppName: "Xcode",
                    copiedAt: Date()
                )
                _ = try? store.capture(fresh, appendToStackIfEnabled: false)
            }
        })

        // 3. HotIndex recent slice (50 items)
        metrics.append(measure(name: "HotIndex recent slice (50)", iterations: 400) { _ in
            _ = hotIndex.recent(limit: 50, pinboardID: nil)
        })

        // 4. HotIndex interactive substring search (ASCII)
        let asciiHotQuery = SearchQuery(text: "checkpoint", limit: 100)
        metrics.append(measure(name: "HotIndex substring search (ASCII)", iterations: 200) { _ in
            _ = hotIndex.search(asciiHotQuery)
        })

        // 5. HotIndex CJK search (Chinese)
        let cjkHotQuery = SearchQuery(text: "数据库慢查询", limit: 100)
        metrics.append(measure(name: "HotIndex CJK search (Chinese)", iterations: 200) { _ in
            _ = hotIndex.search(cjkHotQuery)
        })

        // 6. SQLite FTS5 full-history search (bypasses HotIndex directly)
        let ftsQuery = SearchQuery(text: "fetchSnippet", limit: 100)
        metrics.append(measure(name: "SQLite FTS5 full-history search", iterations: 150) { _ in
            _ = store.database.search(ftsQuery)
        })

        // 7. SQLite faceted search (type:code + date range)
        let facetedQuery = SearchQuery(
            types: [.code],
            dateRange: .last7Days,
            limit: 100
        )
        metrics.append(measure(name: "SQLite faceted search (code + 7d)", iterations: 150) { _ in
            _ = store.database.search(facetedQuery)
        })

        // 8. Blob write + read (64 KB payload)
        let payloadTemplate = makeDeterministicPayload(byteCount: 64 * 1024)
        metrics.append(measure(name: "Blob write + read (64 KB)", iterations: 80) { iteration in
            var buffer = payloadTemplate
            // Mutate the first byte pair so each iteration exercises real atomic disk write + readback.
            buffer[0] = UInt8(iteration & 0xFF)
            buffer[1] = UInt8((iteration >> 8) & 0xFF)
            if let hash = try? store.blobStore.writeBlob(buffer, fileExtension: "bin") {
                _ = store.blobStore.readBlob(hash: hash, fileExtension: "bin")
            }
        })

        let usage = store.blobStore.diskUsage()
        return BenchmarkReport(
            datasetSize: store.database.countItems(),
            databaseBytes: store.database.databaseFileBytes(),
            blobBytes: usage.blobBytes + usage.thumbnailBytes,
            metrics: metrics,
            generatedAt: Date()
        )
    }

    /// Formats a `BenchmarkReport` as a compact Markdown summary table.
    /// - Parameter report: Benchmark output produced by `run(datasetSize:tempDirectory:)`.
    /// - Returns: Markdown report string.
    public static func formatMarkdown(_ report: BenchmarkReport) -> String {
        let formatter = ISO8601DateFormatter()
        let dbMB = Double(report.databaseBytes) / (1024.0 * 1024.0)
        let blobMB = Double(report.blobBytes) / (1024.0 * 1024.0)

        var lines: [String] = [
            "### ClipJetCore Benchmark Report",
            "",
            "- **Dataset size**: \(report.datasetSize) items",
            String(format: "- **SQLite size (incl. WAL)**: %.2f MB", dbMB),
            String(format: "- **Blob + thumbnail size**: %.2f MB", blobMB),
            "- **Generated at**: \(formatter.string(from: report.generatedAt))",
            "",
            "| Benchmark | Iterations | P50 (ms) | P95 (ms) | P99 (ms) | Mean (ms) | Ops/sec |",
            "| --- | ---: | ---: | ---: | ---: | ---: | ---: |"
        ]

        for metric in report.metrics {
            lines.append(String(
                format: "| %@ | %d | %.3f | %.3f | %.3f | %.3f | %.0f |",
                metric.name,
                metric.iterations,
                metric.p50Ms,
                metric.p95Ms,
                metric.p99Ms,
                metric.meanMs,
                metric.opsPerSecond
            ))
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Private Helpers

    private static func measure(name: String, iterations: Int, body: (Int) -> Void) -> BenchmarkMetric {
        // Warm up once so first-touch page faults and caches settle before sampling.
        body(0)

        var samplesMs: [Double] = []
        samplesMs.reserveCapacity(iterations)
        for index in 1...iterations {
            let start = DispatchTime.now().uptimeNanoseconds
            body(index)
            let end = DispatchTime.now().uptimeNanoseconds
            samplesMs.append(Double(end - start) / 1_000_000.0)
        }

        samplesMs.sort()
        let totalMs = samplesMs.reduce(0, +)
        let meanMs = totalMs / Double(samplesMs.count)
        let opsPerSec = totalMs > 0 ? (Double(samplesMs.count) / (totalMs / 1000.0)) : 0

        return BenchmarkMetric(
            name: name,
            iterations: iterations,
            p50Ms: percentile(samplesMs, p: 0.50),
            p95Ms: percentile(samplesMs, p: 0.95),
            p99Ms: percentile(samplesMs, p: 0.99),
            meanMs: meanMs,
            opsPerSecond: opsPerSec
        )
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let clamped = min(max(p, 0.0), 1.0)
        let rank = Int((clamped * Double(sorted.count - 1)).rounded(.toNearestOrAwayFromZero))
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    private static func makeDeterministicPayload(byteCount: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for idx in 0..<byteCount {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            bytes[idx] = UInt8((state >> 33) & 0xFF)
        }
        return Data(bytes)
    }
}
