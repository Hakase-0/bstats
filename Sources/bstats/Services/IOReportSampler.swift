import Foundation

// MARK: - IOReport private API (libIOReport — same data source as powermetrics,
// Activity Monitor, macmon and Stats)
//
// Signatures follow macmon / Stats / btop. IOReportCopyChannelsInGroup takes five
// arguments; declaring it with two (as the old helpers did) leaves three arguments
// as register garbage, which is what made in-app sampling misbehave under AppKit.
// Copy/Create functions return +1 references (takeRetainedValue); Get functions +0.

private let libIOReport = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY)

private func ioreportFn<T>(_ name: String) -> T? {
    guard let lib = libIOReport, let sym = dlsym(lib, name) else { return nil }
    return unsafeBitCast(sym, to: T.self)
}

private let copyChannelsInGroup: (@convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?)?
    = ioreportFn("IOReportCopyChannelsInGroup")
private let mergeChannels: (@convention(c) (CFMutableDictionary, CFDictionary, CFTypeRef?) -> Void)?
    = ioreportFn("IOReportMergeChannels")
private let createSubscription: (@convention(c) (UnsafeMutableRawPointer?, CFMutableDictionary,
                                                 UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>?,
                                                 UInt64, CFTypeRef?) -> Unmanaged<AnyObject>?)?
    = ioreportFn("IOReportCreateSubscription")
private let createSamples: (@convention(c) (AnyObject, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?)?
    = ioreportFn("IOReportCreateSamples")
private let createSamplesDelta: (@convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?)?
    = ioreportFn("IOReportCreateSamplesDelta")

private let stateGetCount: (@convention(c) (CFDictionary) -> Int32)? = ioreportFn("IOReportStateGetCount")
private let stateGetName: (@convention(c) (CFDictionary, Int32) -> Unmanaged<CFString>?)? = ioreportFn("IOReportStateGetNameForIndex")
private let stateGetResidency: (@convention(c) (CFDictionary, Int32) -> Int64)? = ioreportFn("IOReportStateGetResidency")
private let simpleGetInteger: (@convention(c) (CFDictionary, Int32) -> Int64)? = ioreportFn("IOReportSimpleGetIntegerValue")
private let channelGetName: (@convention(c) (CFDictionary) -> Unmanaged<CFString>?)? = ioreportFn("IOReportChannelGetChannelName")
private let channelGetUnit: (@convention(c) (CFDictionary) -> Unmanaged<CFString>?)? = ioreportFn("IOReportChannelGetUnitLabel")

/// One delta-sampled IOReport channel.
struct IOReportChannel {
    let raw: CFDictionary
    var group: String { (raw as NSDictionary)["IOReportGroupName"] as? String ?? "" }
    var subgroup: String { (raw as NSDictionary)["IOReportSubGroupName"] as? String ?? "" }
    var name: String { channelGetName?(raw)?.takeUnretainedValue() as String? ?? "" }
    var unit: String { channelGetUnit?(raw)?.takeUnretainedValue() as String? ?? "" }
    var integerValue: Int64 { simpleGetInteger?(raw, 0) ?? 0 }

    /// (state name, residency) pairs for state channels.
    var states: [(name: String, residency: Int64)] {
        guard let count = stateGetCount?(raw), count > 0 else { return [] }
        return (0..<count).map { i in
            (stateGetName?(raw, i)?.takeUnretainedValue() as String? ?? "", stateGetResidency?(raw, i) ?? 0)
        }
    }
}

/// A persistent IOReport subscription sampled in-process. Each `sample()` returns
/// the delta since the previous call, so there's no sleep and no subprocess: the
/// delta covers the whole interval between calls. Not thread-safe — call from one
/// serial queue.
final class IOReportSampler {
    private let subscription: AnyObject
    private let subscribedChannels: CFMutableDictionary
    private var previous: (sample: CFDictionary, time: TimeInterval)?

    /// - Parameter groups: (group, subgroup) pairs; a nil subgroup takes the whole group.
    init?(groups: [(String, String?)]) {
        guard let copy = copyChannelsInGroup, let merge = mergeChannels, let subscribe = createSubscription,
              createSamples != nil, createSamplesDelta != nil else { return nil }
        var merged: CFMutableDictionary?
        for (group, subgroup) in groups {
            guard let ch = copy(group as CFString, subgroup as CFString?, 0, 0, 0)?.takeRetainedValue() else { continue }
            if let m = merged { merge(m, ch, nil) } else { merged = ch }
        }
        guard let channels = merged else { return nil }
        var subbed: Unmanaged<CFMutableDictionary>?
        guard let sub = subscribe(nil, channels, &subbed, 0, nil)?.takeRetainedValue(),
              let subscribed = subbed?.takeRetainedValue() else { return nil }
        subscription = sub
        subscribedChannels = subscribed
    }

    private func takeSample() -> CFDictionary? {
        createSamples?(subscription, subscribedChannels, nil)?.takeRetainedValue()
    }

    /// Channels accumulated since the previous call, and the interval they cover.
    /// The first call — or one after more than `maxAge` seconds, whose average would
    /// be stale — takes a fresh baseline and waits `warmup` seconds (long enough
    /// that a brief burst, like the popover opening, doesn't dominate the reading).
    func sample(warmup: TimeInterval = 1.0, maxAge: TimeInterval = 30) -> (channels: [IOReportChannel], interval: TimeInterval)? {
        let now = ProcessInfo.processInfo.systemUptime
        if previous == nil || now - previous!.time > maxAge {
            guard let base = takeSample() else { return nil }
            previous = (base, now)
            Thread.sleep(forTimeInterval: warmup)
        }
        guard let prev = previous, let current = takeSample() else { return nil }
        let time = ProcessInfo.processInfo.systemUptime
        previous = (current, time)
        guard let delta = createSamplesDelta?(prev.sample, current, nil)?.takeRetainedValue(),
              let list = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return nil }
        return (list.map { IOReportChannel(raw: $0 as CFDictionary) }, max(time - prev.time, 0.05))
    }
}
