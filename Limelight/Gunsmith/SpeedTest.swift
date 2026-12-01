//
//  SpeedTest.swift
//  Exfil
//
//  Network speed test from the phone to the PC, to estimate how the stream
//  will perform:
//  - ping and jitter: timed TCP handshakes to Apollo's HTTPS port (always there);
//  - download speed: parallel downloads from Exfil PC's speed test endpoint
//    (TCP 47920, /exfil/speedtest/download), when Exfil PC is running.
//  Run from the connection monitor; results come back on the main queue.
//

import Foundation
import Network
import UIKit

@objc(ExfilSpeedResult)
final class ExfilSpeedResult: NSObject {
    @objc var pingMs: Double = -1        // median handshake time; -1 if the PC didn't answer
    @objc var jitterMs: Double = -1      // average change between consecutive pings
    @objc var downloadMbps: Double = -1  // -1 if Exfil PC's speed test wasn't reachable
}

@objc(ExfilSpeedTest)
final class ExfilSpeedTest: NSObject, URLSessionDataDelegate {
    static let speedTestPort: UInt16 = 47920
    private static var running: ExfilSpeedTest?

    private let host: String
    private let apolloPort: UInt16
    private let completion: (ExfilSpeedResult) -> Void
    private let result = ExfilSpeedResult()
    private let queue = DispatchQueue(label: "exfil.speedtest")

    private var session: URLSession?
    private var bytes: Int64 = 0
    private var firstByte: CFTimeInterval = 0
    private var lastByte: CFTimeInterval = 0
    private var gotResponse = false
    private var finished = false
    private var completedTasks = 0

    /// `address` is the PC address the stream uses (may include a port); `httpsPort` is Apollo's.
    @objc static func run(address: String, httpsPort: UInt16, completion: @escaping (ExfilSpeedResult) -> Void) {
        let test = ExfilSpeedTest(host: stripPort(address), apolloPort: httpsPort == 0 ? 47984 : httpsPort, completion: completion)
        running = test
        test.start()
    }

    private init(host: String, apolloPort: UInt16, completion: @escaping (ExfilSpeedResult) -> Void) {
        self.host = host
        self.apolloPort = apolloPort
        self.completion = completion
    }

    private static func stripPort(_ address: String) -> String {
        if address.hasPrefix("["), let end = address.firstIndex(of: "]") {
            return String(address[address.index(after: address.startIndex)..<end])
        }
        let parts = address.split(separator: ":")
        return parts.count == 2 ? String(parts[0]) : address
    }

    private func start() {
        measurePings(remaining: 12, samples: []) { [weak self] samples in
            guard let self else { return }
            if !samples.isEmpty {
                let sorted = samples.sorted()
                self.result.pingMs = sorted[sorted.count / 2]
                if samples.count > 1 {
                    var diffs = 0.0
                    for i in 1..<samples.count { diffs += abs(samples[i] - samples[i - 1]) }
                    self.result.jitterMs = diffs / Double(samples.count - 1)
                }
            }
            self.measureDownload()
        }
    }

    // MARK: Ping: time a TCP handshake (about one round trip)

    private func measurePings(remaining: Int, samples: [Double], done: @escaping ([Double]) -> Void) {
        guard remaining > 0, let port = NWEndpoint.Port(rawValue: apolloPort) else { done(samples); return }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: .tcp)
        let started = CACurrentMediaTime()
        var finished = false
        let finish: (Double?) -> Void = { [weak self] ms in
            guard !finished else { return }
            finished = true
            connection.cancel()
            var next = samples
            if let ms { next.append(ms) }
            // Two failures in a row with nothing measured: the PC isn't answering
            if ms == nil && samples.isEmpty && remaining <= 10 { done(next); return }
            self?.queue.asyncAfter(deadline: .now() + 0.05) {
                self?.measurePings(remaining: remaining - 1, samples: next, done: done)
            }
        }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready: finish((CACurrentMediaTime() - started) * 1000)
            case .failed, .cancelled: finish(nil)
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 1.5) { finish(nil) }
    }

    // MARK: Download: 4 parallel streams for ~5 seconds

    private func measureDownload() {
        let urlHost = host.contains(":") ? "[\(host)]" : host
        guard let url = URL(string: "http://\(urlHost):\(Self.speedTestPort)/exfil/speedtest/download?bytes=\(32 << 20)") else {
            finish(); return
        }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        let delegateQueue = OperationQueue()
        delegateQueue.underlyingQueue = queue
        delegateQueue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
        self.session = session
        for _ in 0..<4 { session.dataTask(with: url).resume() }
        // Stop after 5 s of data, or give up after 3 s with nothing
        queue.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.gotResponse else { return }
            self.finish()
        }
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in self?.finish() }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard (dataTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
        gotResponse = true
        let now = CACurrentMediaTime()
        if firstByte == 0 { firstByte = now }
        lastByte = now
        bytes += Int64(data.count)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        completedTasks += 1
        if completedTasks == 4 { finish() }   // all downloads done early (a very fast link)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        session = nil
        let seconds = lastByte - firstByte
        if gotResponse && seconds > 0.01 && bytes > 0 {
            result.downloadMbps = Double(bytes) * 8 / seconds / 1_000_000
        }
        let result = self.result
        let completion = self.completion
        DispatchQueue.main.async {
            completion(result)
            if ExfilSpeedTest.running === self { ExfilSpeedTest.running = nil }
        }
    }
}
