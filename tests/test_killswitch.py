import importlib.util
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parents[1] / "blanc-killswitch.py"
spec = importlib.util.spec_from_file_location("blanc_killswitch", SOURCE)
killswitch = importlib.util.module_from_spec(spec)
spec.loader.exec_module(killswitch)

LSOF = """
VPNNetwor 1 user 4u IPv4 0x1 0t0 TCP 192.0.2.11:4->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 5u IPv4 0x1 0t0 TCP 192.0.2.11:5->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 6u IPv4 0x1 0t0 TCP 192.0.2.11:6->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 7u IPv4 0x1 0t0 TCP 192.0.2.11:7->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 8u IPv4 0x1 0t0 TCP 192.0.2.11:8->203.0.113.10:443 (ESTABLISHED)
VPNNetwor 1 user 9u IPv4 0x1 0t0 TCP 192.0.2.11:9->198.51.100.30:443 (ESTABLISHED)
VPNNetwor 1 user 10u IPv4 0x1 0t0 TCP 192.0.2.11:10->192.168.1.1:80 (ESTABLISHED)
VPNNetwor 1 user 11u IPv4 0x1 0t0 TCP 192.0.2.11:11->198.51.100.20:443 (SYN_SENT)
VPNNetwor 1 user 12u IPv4 0x1 0t0 TCP 198.18.0.1:12->1.1.1.1:443 (ESTABLISHED)
"""


class KillswitchTests(unittest.TestCase):
    def test_tunnel_server_is_the_busy_address(self):
        established, starting = killswitch.parse_lsof(LSOF)
        active, remembered = killswitch.select_servers(established, starting, set())
        self.assertEqual(remembered, {"203.0.113.10"})
        self.assertIn("203.0.113.10", active)
        self.assertIn("198.51.100.30", active)
        self.assertNotIn("198.51.100.30", remembered)
        self.assertNotIn("192.168.1.1", active)
        self.assertNotIn("1.1.1.1", active)

    def test_new_server_is_allowed_before_it_is_busy(self):
        active, remembered = killswitch.select_servers(
            {"203.0.113.20": 2}, set(), {"203.0.113.10"}
        )
        self.assertIn("203.0.113.20", active)
        self.assertIn("203.0.113.10", active)
        self.assertEqual(remembered, {"203.0.113.10"})

    def test_new_dial_is_allowed_without_becoming_the_saved_server(self):
        established, starting = killswitch.parse_lsof(LSOF)
        active, remembered = killswitch.select_servers(established, starting, set())
        self.assertIn("198.51.100.20", active)
        self.assertNotIn("198.51.100.20", remembered)

    def test_last_server_stays_allowed_when_the_tunnel_drops(self):
        active, remembered = killswitch.select_servers({}, set(), {"203.0.113.10"})
        self.assertEqual(active, {"203.0.113.10"})
        self.assertEqual(remembered, {"203.0.113.10"})

    def test_tailscale_peer_is_allowed_without_replacing_the_server(self):
        listed = "tail 1 root 5u IPv4 0x1 0t0 UDP 192.0.2.11:41641->203.0.113.50:41641\n"
        peers = killswitch.public_destinations(listed)
        active, remembered = killswitch.with_side_channel(
            {"203.0.113.10"}, {"203.0.113.10"}, peers
        )
        self.assertEqual(peers, {"203.0.113.50"})
        self.assertIn("203.0.113.50", active)
        self.assertEqual(remembered, {"203.0.113.10"})

    def test_private_and_tunnel_addresses_are_ignored(self):
        self.assertTrue(killswitch.skip_dest("192.168.1.1"))
        self.assertTrue(killswitch.skip_dest("198.18.0.1"))
        self.assertTrue(killswitch.skip_source("198.18.0.1"))
        self.assertFalse(killswitch.skip_dest("198.51.100.20"))


if __name__ == "__main__":
    unittest.main()
