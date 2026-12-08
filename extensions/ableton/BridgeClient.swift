import Darwin
import Foundation

typealias JSON = [String: Any]

enum BridgeClient {
    static var port: UInt16 {
        if let raw = ProcessInfo.processInfo.environment["FRIDAY_ABLETON_PORT"], let parsed = UInt16(raw) {
            return parsed
        }
        return UInt16(RemoteScript.defaultPort)
    }

    static func send(_ cmd: String, args: JSON = [:], timeout: TimeInterval = 10.0) -> JSON {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return ["error": "Could not open local socket to Ableton Live."]
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectResult < 0 {
            if errno != EINPROGRESS {
                return notConnectedError()
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let ready = Darwin.poll(&pfd, 1, 800)
            guard ready > 0 else {
                return notConnectedError()
            }
            var soError: Int32 = 0
            var soLen = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &soLen)
            if soError != 0 {
                return notConnectedError()
            }
        }

        _ = fcntl(fd, F_SETFL, flags)
        var tv = timeval(tv_sec: Int(max(1.0, timeout)), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let payload: JSON = ["cmd": cmd, "args": args, "timeout": timeout]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payload) else {
            return ["error": "Failed to encode command for Ableton Live."]
        }
        var packet = jsonData
        packet.append(0x0A)

        let sentAll = packet.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            var offset = 0
            while offset < packet.count {
                let n = Darwin.send(fd, base.advanced(by: offset), packet.count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
        guard sentAll else {
            return ["error": "Failed to send command to Ableton Live."]
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 16384)
        while true {
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            responseData.append(chunk, count: n)
            if chunk[0..<n].contains(0x0A) { break }
        }

        guard !responseData.isEmpty else {
            return ["error": "Ableton Live closed the connection before replying."]
        }
        let lineData = responseData.split(separator: 0x0A).first.map(Data.init) ?? responseData
        guard let decoded = (try? JSONSerialization.jsonObject(with: lineData)) as? JSON else {
            return ["error": "Ableton Live returned unreadable JSON."]
        }
        return decoded
    }

    private static func notConnectedError() -> JSON {
        [
            "error": "Could not connect to Ableton Live on 127.0.0.1:\(port). Make sure Ableton Live is open and 'FridayStudio' is selected under Settings -> Link, Tempo & MIDI -> Control Surface (call ableton_status with action='setup' to install the script)."
        ]
    }
}
