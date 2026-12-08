"""Tests for tools/logcollector.py. Run: python3 -I -m unittest discover -s tools/tests -v"""
import os, sys, unittest

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import logcollector  # noqa: E402


class AnnounceCommandTests(unittest.TestCase):
    def test_prefers_avahi(self):
        cmd = logcollector.announce_command("Player-Log", 8770, which=lambda b: "/usr/bin/" + b)
        self.assertEqual(cmd, ["avahi-publish", "-s", "Player-Log", "_playerlog._tcp", "8770"])

    def test_falls_back_to_dns_sd(self):
        cmd = logcollector.announce_command("Player-Log", 8770, which=lambda b: "/usr/bin/dns-sd" if b == "dns-sd" else None)
        self.assertEqual(cmd, ["dns-sd", "-R", "Player-Log", "_playerlog._tcp", "local", "8770"])

    def test_none_without_tools(self):
        self.assertIsNone(logcollector.announce_command("Player-Log", 8770, which=lambda b: None))


if __name__ == "__main__":
    unittest.main()
