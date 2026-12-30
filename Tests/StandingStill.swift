import Darwin
import Foundation

// For testing alone, never to be merged: says where the app is while its main thread stands still.
@_silgen_name("backtrace") private func frames(_ to: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ most: Int32) -> Int32
@_silgen_name("backtrace_symbols_fd") private func names(_ of: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ count: Int32, _ to: Int32)

private let room = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 90)
nonisolated(unsafe) private var file: Int32 = -1
nonisolated(unsafe) private var beat = ProcessInfo.processInfo.systemUptime
nonisolated(unsafe) private var main: pthread_t?
nonisolated(unsafe) private var timer: DispatchSourceTimer?

func say(_ words: String) {
    let line = "\(Date().formatted(.iso8601.time(includingFractionalSeconds: true))) \(words)\n"
    line.withCString { _ = write(file, $0, strlen($0)) }
}

@MainActor func watchForStandingStill() {
    guard main == nil else { return }
    main = pthread_self()
    file = open("/tmp/standing-still.txt", O_WRONLY | O_CREAT | O_APPEND, 0o666)
    room.initialize(repeating: nil, count: 90)
    signal(SIGUSR1) { _ in names(room, frames(room, 90), file) }
    let ticks = DispatchSource.makeTimerSource(queue: .main)
    ticks.schedule(deadline: .now(), repeating: 0.02)
    ticks.setEventHandler { beat = ProcessInfo.processInfo.systemUptime }
    ticks.resume()
    timer = ticks
    let thread = Thread {
        var last = ProcessInfo.processInfo.systemUptime, told = 0.0, isStill = false
        while true {
            usleep(50_000)
            let now = ProcessInfo.processInfo.systemUptime
            if now - last > 0.3 { say("the whole app got no time for \(Int((now - last) * 1000)) ms") }
            last = now
            let still = now - beat
            if still > 0.4, now - told > 0.5 {
                told = now
                isStill = true
                say("STILL for \(Int(still * 1000)) ms, at:")
                pthread_kill(main!, SIGUSR1)
                close(open("/tmp/standing-still.now", O_WRONLY | O_CREAT, 0o666))
            } else if still < 0.2, isStill {
                isStill = false
                say("goes on")
            }
        }
    }
    thread.qualityOfService = .userInteractive
    thread.start()
}
