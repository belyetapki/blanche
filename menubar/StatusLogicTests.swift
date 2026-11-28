import Foundation

@main
enum StatusLogicTestMain {
    static func main() {
        run()
    }
}

private var failures = 0

private func expect(_ condition: Bool, _ name: String) {
    if condition {
        print("ok  \(name)")
    } else {
        failures += 1
        print("FAIL  \(name)")
    }
}

private func run() {
let connectedStatus = """
Connected
Extended Status <dictionary> {
  DNSServers : <array> {
    0 : 1.1.1.1
    1 : 8.8.8.8
  }
  IPv4 : <dictionary> {
    Addresses : <array> {
      0 : 198.18.0.1
    }
    InterfaceName : utun7
  }
}
"""

expect(StatusLogic.isConnected(connectedStatus), "подключённый статус")
expect(!StatusLogic.isConnected("Connecting\n"), "ещё не Connected")
expect(!StatusLogic.isConnected("Disconnected\n"), "VPN выключен")
expect(StatusLogic.value(after: "InterfaceName :", in: connectedStatus) == "utun7", "имя туннеля")
expect(StatusLogic.firstAddress(in: connectedStatus) == "198.18.0.1", "адрес туннеля")
expect(StatusLogic.dnsServers(in: connectedStatus) == ["1.1.1.1", "8.8.8.8"], "DNS")
expect(StatusLogic.routeInterface("   interface: utun7\n") == "utun7", "маршрут")

let lsof = """
VPNNetwor 1 user 1u IPv4 0x1 0t0 TCP 127.0.0.1:1->127.0.0.1:2 (ESTABLISHED)
VPNNetwor 1 user 2u IPv4 0x1 0t0 TCP 198.18.0.1:1->1.1.1.1:443 (ESTABLISHED)
VPNNetwor 1 user 3u IPv4 0x1 0t0 TCP 192.0.2.11:3->192.168.12.126:7000 (SYN_SENT)
VPNNetwor 1 user 4u IPv4 0x1 0t0 TCP 192.0.2.11:4->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 5u IPv4 0x1 0t0 TCP 192.0.2.11:5->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 6u IPv4 0x1 0t0 TCP 192.0.2.11:6->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 7u IPv4 0x1 0t0 TCP 192.0.2.11:7->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 8u IPv4 0x1 0t0 TCP 192.0.2.11:8->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 9u IPv4 0x1 0t0 TCP 192.0.2.11:9->198.51.100.30:443 (ESTABLISHED)
VPNNetwor 1 user 10u IPv4 0x1 0t0 TCP 192.0.2.11:10->198.51.100.30:443 (ESTABLISHED)
VPNNetwor 1 user 11u IPv4 0x1 0t0 TCP 192.0.2.11:11->198.51.100.20:443 (SYN_SENT)
"""

let peers = StatusLogic.peers(fromLsof: lsof)
expect(StatusLogic.tunnelPeers(peers).map(\.ip) == ["203.0.113.10"], "сервер — адрес с множеством соединений")
expect(StatusLogic.bypassPeers(peers).map(\.ip) == ["198.51.100.30"], "редкие адреса идут мимо туннеля")
expect(!peers.contains { $0.ip == "192.168.12.126" }, "локальная сеть не считается сервером")
expect(!peers.contains { $0.ip == "1.1.1.1" }, "сокеты изнутри туннеля не считаются")
expect(peers.contains { $0.ip == "198.51.100.20" && $0.starting }, "новый адрес виден ещё на SYN")

let exitJSON = Data(#"{"success":true,"country":"Великобритания","country_code":"GB","ip":"198.51.100.20"}"#.utf8)
expect(StatusLogic.place(fromJSON: exitJSON) == StatusLogic.Place(name: "Великобритания", code: "GB"), "страна берётся из ответа про выходной IP")
expect(StatusLogic.place(fromJSON: Data(#"{"success":false}"#.utf8)) == nil, "ошибка геолокации не даёт страну")
expect(StatusLogic.barCountry(connected: true, name: "Великобритания") == "Великобритания", "страна рядом со щитом")
expect(StatusLogic.barCountry(connected: false, name: "Великобритания") == "", "без VPN страна не показывается")

let rules = """
pass out quick inet from any to 10.0.0.0/8 keep state
pass out quick inet proto tcp from any to 203.0.113.10 keep state
block drop out quick on en0 all
"""
expect(StatusLogic.allowedIPs(in: rules, serversFile: false) == ["203.0.113.10"], "из правил pf берётся только адрес сервера")

let start = Date(timeIntervalSince1970: 1_700_000_000)
var alarm = KillSwitchAlarm()
let quiet = alarm.next(connected: false, filterRunning: false, now: start.addingTimeInterval(30))
expect(!quiet.notify && quiet.state.downSince == nil, "без kill switch уведомления нет")
let began = alarm.next(connected: false, filterRunning: true, now: start)
expect(!began.notify, "сразу после обрыва ещё ждём")
alarm = began.state
let early = alarm.next(connected: false, filterRunning: true, now: start.addingTimeInterval(5))
expect(!early.notify, "короткий обрыв не тревожит")
let due = early.state.next(connected: false, filterRunning: true, now: start.addingTimeInterval(6))
expect(due.notify && due.state.announced, "через 6 секунд приходит уведомление")
let repeatDrop = due.state.next(connected: false, filterRunning: true, now: start.addingTimeInterval(20))
expect(!repeatDrop.notify, "одно падение — одно уведомление")
let restored = repeatDrop.state.next(connected: true, filterRunning: true, now: start.addingTimeInterval(30))
expect(!restored.notify && restored.state.downSince == nil, "после включения VPN отсчёт сбрасывается")

if failures == 0 {
    print("все проверки прошли")
} else {
    fputs("не прошло проверок: \(failures)\n", stderr)
    exit(1)
}
}
