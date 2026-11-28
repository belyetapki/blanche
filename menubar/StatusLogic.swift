import Foundation

enum StatusLogic {
    struct Peer: Equatable {
        var ip: String
        var count: Int
        var starting: Bool
    }

    struct Place: Equatable {
        var name: String
        var code: String
    }

    static func isConnected(_ status: String) -> Bool {
        status.hasPrefix("Connected")
    }

    static func routeInterface(_ route: String) -> String {
        route
            .split(separator: "\n")
            .first { $0.contains("interface:") }
            .map { $0.replacingOccurrences(of: "interface:", with: "").trimmingCharacters(in: .whitespaces) } ?? ""
    }

    static func barCountry(connected: Bool, name: String) -> String {
        connected ? name : ""
    }

    static func peers(fromLsof listed: String) -> [Peer] {
        var established: [String: Int] = [:]
        var starting: [String: Int] = [:]
        for line in listed.split(separator: "\n") {
            let text = String(line)
            guard text.contains("->") else { continue }
            let fields = text.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 9 else { continue }
            let name = fields[8]
            let parts = name.split(separator: ">", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { continue }
            let source = host(String(parts[0]).replacingOccurrences(of: "-", with: ""))
            let destination = host(parts[1])
            guard !skipSource(source), !skipDestination(destination) else { continue }
            if text.contains("ESTABLISHED") {
                established[destination, default: 0] += 1
            } else if text.contains("SYN_SENT") {
                starting[destination, default: 0] += 1
            }
        }
        var result = established.map { Peer(ip: $0.key, count: $0.value, starting: false) }
        for (ip, count) in starting where established[ip] == nil {
            result.append(Peer(ip: ip, count: count, starting: true))
        }
        return result.sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs.ip < rhs.ip
        }
    }

    static func tunnelPeers(_ peers: [Peer]) -> [Peer] {
        peers.filter { $0.count >= 5 && !$0.starting }
    }

    static func bypassPeers(_ peers: [Peer]) -> [Peer] {
        peers.filter { $0.count < 5 && !$0.starting }
    }

    static func place(fromJSON data: Data) -> Place? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["success"] as? Bool) == true,
              let name = json["country"] as? String,
              let code = json["country_code"] as? String,
              !name.isEmpty else { return nil }
        return Place(name: name, code: code)
    }

    static func allowedIPs(in text: String, serversFile: Bool) -> [String] {
        if serversFile {
            return text.split(separator: "\n").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        var found: [String] = []
        for line in text.split(separator: "\n") {
            guard line.contains("pass out") && line.contains(" to ") else { continue }
            let parts = line.split(separator: " ")
            guard let to = parts.firstIndex(of: "to"), parts.indices.contains(to + 1) else { continue }
            let ip = String(parts[to + 1])
            if ip.contains("/") || ip == "any" { continue }
            if !found.contains(ip) { found.append(ip) }
        }
        return found
    }

    static func value(after marker: String, in text: String) -> String {
        for line in text.split(separator: "\n") {
            let row = String(line)
            guard let range = row.range(of: marker) else { continue }
            return row[range.upperBound...].trimmingCharacters(in: .whitespaces)
        }
        return ""
    }

    static func firstAddress(in text: String) -> String {
        var inAddresses = false
        for line in text.split(separator: "\n") {
            let row = String(line)
            if row.contains("Addresses") { inAddresses = true; continue }
            if inAddresses, let range = row.range(of: ": ") {
                return row[range.upperBound...].trimmingCharacters(in: .whitespaces)
            }
            if inAddresses && row.contains("}") { break }
        }
        return ""
    }

    static func dnsServers(in text: String) -> [String] {
        var reading = false
        var servers: [String] = []
        for line in text.split(separator: "\n") {
            let row = String(line)
            if row.contains("DNSServers") { reading = true; continue }
            if reading && row.contains("}") { break }
            if reading, let range = row.range(of: ": ") {
                let value = row[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { servers.append(value) }
            }
        }
        return servers
    }

    static func host(_ endpoint: String) -> String {
        var value = endpoint.split(separator: " ").first.map(String.init) ?? endpoint
        value = value.split(separator: "%").first.map(String.init) ?? value
        if value.hasPrefix("[") {
            return value.dropFirst().split(separator: "]").first.map(String.init) ?? value
        }
        guard let colon = value.lastIndex(of: ":") else { return value }
        return String(value[..<colon])
    }

    static func skipSource(_ host: String) -> Bool {
        if host == "127.0.0.1" || host == "::1" || host.hasPrefix("fe80:") { return true }
        if host.hasPrefix("198.18.") || host.hasPrefix("198.19.") { return true }
        return false
    }

    static func skipDestination(_ host: String) -> Bool {
        if host.isEmpty || host == "127.0.0.1" || host == "::1" || host.hasPrefix("fe80:") { return true }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return host.contains(":") ? false : true }
        let a = octets[0]
        let b = octets[1]
        if a == 10 || a == 127 || a == 0 { return true }
        if a == 192 && b == 168 { return true }
        if a == 169 && b == 254 { return true }
        if a == 172 && (16...31).contains(b) { return true }
        if a == 198 && (b == 18 || b == 19) { return true }
        if a >= 224 { return true }
        return false
    }
}

struct KillSwitchAlarm: Equatable {
    var downSince: Date?
    var announced = false

    func next(connected: Bool, filterRunning: Bool, now: Date, hold: TimeInterval = 6) -> (state: KillSwitchAlarm, notify: Bool) {
        guard !connected, filterRunning else {
            return (KillSwitchAlarm(), false)
        }
        let since = downSince ?? now
        if announced || now.timeIntervalSince(since) < hold {
            return (KillSwitchAlarm(downSince: since, announced: announced), false)
        }
        return (KillSwitchAlarm(downSince: since, announced: true), true)
    }
}
