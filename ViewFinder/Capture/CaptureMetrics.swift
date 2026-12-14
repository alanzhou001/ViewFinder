import CoreMedia
import Foundation

struct CaptureIntent {
    let task: UUID
    let mode: GuideMode
    let target: FramingTarget?
    let enabled: Bool
    let locked: Bool
}

// Only scalar settings and anonymous intent. No scene text, device identifiers, files or images.
struct CaptureTiming {
    struct Group: Hashable {
        let version: UInt64
        let format: PhotoFormat
        let size: PhotoSize?
        let manualExposure: Bool
    }

    let pressed: TimeInterval
    let intent: CaptureIntent
    let group: Group
    let iso, shutter, aperture, ev, focus, temperature: Double
    let focusLocked, whiteBalanceLocked: Bool
    var requestID: Int64?
    var submitted: TimeInterval?
    var returned: TimeInterval?
    var callback: TimeInterval?
    var receipt: TimeInterval?
    var outcome: OriginalStatus?

    init(pressed: TimeInterval, intent: CaptureIntent, state: CameraState) {
        self.pressed = pressed
        self.intent = intent
        group = Group(version: state.configurationID, format: state.photoFormat, size: state.photoSize,
                      manualExposure: state.exposureLocked)
        iso = state.iso
        shutter = state.shutter
        aperture = state.aperture
        ev = state.ev
        focus = state.focusPosition
        temperature = state.whiteBalanceTemperature
        focusLocked = state.focusLocked
        whiteBalanceLocked = state.whiteBalanceLocked
    }

    func milliseconds(to timestamp: TimeInterval?) -> Double? {
        guard let timestamp, timestamp.isFinite, pressed.isFinite, timestamp >= pressed else { return nil }
        return (timestamp - pressed) * 1000
    }
}

struct CaptureMetrics {
    enum Event {
        case attempt(CaptureTiming)
        case callback(Int64, TimeInterval)
        case receipt(Int64, TimeInterval, OriginalStatus)
    }

    static let capacity = 256
    static var now: TimeInterval { CMClockGetTime(CMClockGetHostTimeClock()).seconds }
    private(set) var records: [CaptureTiming] = []

    mutating func record(_ event: Event) {
        switch event {
        case .attempt(let row):
            if let id = row.requestID, records.contains(where: { $0.requestID == id }) { return }
            if records.count == Self.capacity { records.removeFirst() }
            records.append(row)
        case .callback(let id, let time):
            guard let i = index(id, time), records[i].callback == nil else { return }
            records[i].callback = time
        case .receipt(let id, let time, let status):
            guard let i = index(id, time), records[i].receipt == nil else { return }
            records[i].receipt = time
            records[i].outcome = status
        }
    }

    private func index(_ id: Int64, _ time: TimeInterval) -> Int? {
        guard time.isFinite, let i = records.lastIndex(where: { $0.requestID == id }),
              let submitted = records[i].submitted, time >= submitted else { return nil }
        return i
    }

    static func p95(_ values: [Double]) -> Double? {
        let ordered = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !ordered.isEmpty else { return nil }
        return ordered[Int(ceil(Double(ordered.count) * 0.95)) - 1]
    }

    var report: String {
        func ms(_ value: Double?) -> String { value.map { String(format: "%.2f ms", $0) } ?? "—" }
        var lines = ["T01 · 最近 \(records.count) 次按下，仅保留本次运行的最近 \(Self.capacity) 次",
                     "P95 按控制器接收到调用 capturePhoto 前计算。未提交项单列，提交后写入失败仍计入延迟。"]
        let groups = Dictionary(grouping: records, by: \.group)
        for (key, rows) in groups.sorted(by: { $0.value[0].pressed < $1.value[0].pressed }) {
            let label = key.manualExposure ? "手动曝光" : "自动曝光"
            lines.append("配置 \(key.version) · \(key.format.title) · \(key.size?.id ?? "—") · \(label)")
            var scores: [Double] = []
            for enabled in [false, true] {
                let attempts = rows.filter { $0.intent.enabled == enabled }
                let delays = attempts.compactMap { $0.milliseconds(to: $0.submitted) }
                let value = Self.p95(delays)
                let failures = attempts.filter { $0.outcome == .failed || $0.outcome == .partial }.count
                let local = attempts.filter { $0.outcome == .recoverable }.count
                let pending = attempts.filter { $0.submitted != nil && $0.receipt == nil }.count
                lines.append("AI \(enabled ? "开" : "关") · 提交 \(delays.count) · P95 \(ms(value)) · 未提交 \(attempts.count - delays.count) · 失败或部分 \(failures) · 暂存 \(local) · 待回执 \(pending)")
                if delays.count >= 50, let value { scores.append(value) }
            }
            lines.append(scores.count == 2 ? "P95 绝对差 \(ms(abs(scores[1] - scores[0]))) · 目标 ≤20 ms" : "开关各需至少 50 次提交")
        }
        if let row = records.last(where: { $0.submitted != nil }) {
            lines.append("最近提交 · \(row.intent.mode.rawValue) · 从按下起计时")
            lines.append("调用前 \(ms(row.milliseconds(to: row.submitted))) · 返回 \(ms(row.milliseconds(to: row.returned)))")
            lines.append("willCapture 回调 \(ms(row.milliseconds(to: row.callback)))（非传感器曝光时刻）· 写入回执 \(ms(row.milliseconds(to: row.receipt)))")
        }
        return lines.joined(separator: "\n")
    }
}
