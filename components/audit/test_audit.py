"""Run: python3 -m unittest test_audit   (no server, no Docker, no network)"""
import importlib.machinery
import importlib.util
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
loader = importlib.machinery.SourceFileLoader("jc_audit", os.path.join(HERE, "jc-audit"))
audit = importlib.util.module_from_spec(importlib.util.spec_from_loader("jc_audit", loader))
loader.exec_module(audit)


class Versions(unittest.TestCase):
    def test_reads_the_number_out_of_a_tag(self):
        for tag, want in {"v3.4.3": (3, 4, 3), "2.5.13-slim": (2, 5, 13), "gows-2026.9.2": (2026, 9, 2),
                          "latest": None, "16": None, "": None, None: None}.items():
            self.assertEqual(audit.version(tag), want, tag)

    def test_which_version_runs(self):
        for tag, label, want in (("v1.3.2", "v1.3", (1, 3, 2)), ("stable", "2026.10.4", (2026, 10, 4)), ("0.36.0", None, (0, 36, 0)),
                                 ("0.3.1-own", "1.4.5-slim", (1, 4, 5)), ("latest", "sha-e98fbb4a", None)):
            self.assertEqual(audit.running_version(tag, label), want, tag)

    def test_ranges_as_projects_write_them(self):
        cases = [((1, 37, 4), ">= 1.22.0, <= 1.37.4", True), ((1, 37, 5), ">= 1.22.0, <= 1.37.4", False),
                 ((2, 50, 20), "< 1.123.112", False), ((2, 42, 6), ">=2.0.0 <2.50.0", True),
                 ((3, 3, 6), "<= v3.3.6", True), ((3, 4, 0), "<= v3.3.6", False), ((3, 4), "< 3.4.0", False),
                 ((1, 9), "< 1.10", True), ((2, 1, 0), "2.1.0", True), ((2, 1, 1), "= 2.1.0", False),
                 ((3, 0, 5), "< 2.9 || >= 3.0, < 3.1", True), ((2, 9, 5), "< 2.9 || >= 3.0, < 3.1", False)]
        for running, wanted, answer in cases:
            self.assertIs(audit.affected(running, wanted), answer, (running, wanted))

    def test_the_closest_release_line_decides_what_is_fixed(self):
        fixes = "1.123.112, >= 2.50.19, >= 3.7.5, >= 3.8.1"
        for running, answer in {(2, 50, 20): True, (2, 50, 19): True, (2, 42, 6): False, (2, 50, 18): False, (3, 7, 6): True,
                                (3, 8, 0): False, (3, 9, 0): True, (1, 123, 100): False}.items():
            self.assertIs(audit.already_fixed(running, fixes), answer, running)
        self.assertTrue(audit.already_fixed((3, 6, 3), "2.13.2"))         # an old line's fix, a newer line runs
        self.assertFalse(audit.already_fixed((8, 40, 0), "9.11.1"))       # fixed only in the next line
        self.assertFalse(audit.already_fixed((8, 37), "8.40.0"))
        for nothing in ("", None, "> main@4eb1003"):
            self.assertFalse(audit.already_fixed((2, 1), nothing))

    def test_a_range_it_cannot_read_is_never_called_safe(self):
        for wanted in ("", None, "all versions", "2.0.0 - 2.4.1", "2.0.0, 2.1.0"):
            self.assertIsNone(audit.affected((2, 1, 0), wanted), wanted)


class Connections(unittest.TestCase):
    RULES = "# x\n172.30.100.10 | 172.17.0.1 | 22,5678 | n8n\n172.30.111.0/24|172.17.0.1|5678|mail\n"

    def test_only_what_is_listed(self):
        rules = audit.allow_rules(self.RULES)
        self.assertTrue(audit.allowed(rules, ["172.30.100.10"], "172.17.0.1", 22))
        self.assertTrue(audit.allowed(rules, ["172.30.5.5", "172.30.111.9"], "172.17.0.1", 5678))
        self.assertFalse(audit.allowed(rules, ["172.30.111.9"], "172.17.0.1", 22))
        self.assertFalse(audit.allowed(rules, ["172.30.100.11"], "172.17.0.1", 22))
        self.assertFalse(audit.allowed(rules, ["172.30.100.10"], "192.168.1.1", 22))

    def test_a_no_internet_line_is_not_a_connection(self):
        text = self.RULES + "172.30.118.0/24|no-internet|-|files\n# 172.30.119.0/24|no-internet|-|off\n"
        self.assertEqual(audit.allow_rules(text), audit.allow_rules(self.RULES))
        self.assertEqual([str(n) for n in audit.closed_networks(text)], ["172.30.118.0/24"])

    def test_exceptions_of_the_isolate_files_count(self):
        with tempfile.TemporaryDirectory() as d:
            os.mkdir(d + "/isolate")
            with open(d + "/isolate/mail.conf", "w") as f:
                f.write('SUBNET=172.30.111.0/24\nGATEWAY=172.17.0.1\nALLOW_HOST="any:5678 172.30.111.3:9000"\n')
            old, audit.ETC = audit.ETC, d
            try:
                rules = audit.isolate_rules()
            finally:
                audit.ETC = old
        self.assertTrue(audit.allowed(rules, ["172.30.111.9"], "172.17.0.1", 5678))
        self.assertTrue(audit.allowed(rules, ["172.30.111.3"], "172.17.0.1", 9000))
        self.assertFalse(audit.allowed(rules, ["172.30.111.9"], "172.17.0.1", 9000))

    def test_listeners_leave_out_loopback(self):
        text = ("LISTEN 0 4096 127.0.0.1:5432 0.0.0.0:*\nLISTEN 0 4096 0.0.0.0:22 0.0.0.0:*\n"
                "LISTEN 0 4096 [::1]:631 [::]:*\nLISTEN 0 4096 127.0.0.53%lo:53 0.0.0.0:*\nLISTEN 0 511 *:3000 *:*\n")
        self.assertEqual(audit.listeners(text), {("0.0.0.0", 22), ("*", 3000)})


class Report(unittest.TestCase):
    def test_accepted_findings_stay_visible_with_the_reason(self):
        found = [("WARN", "container: files sees all of /mnt/storage"), ("FAIL", "ufw is not active"), ("OK", "files: fine")]
        got = audit.accept(found, "# note\nfiles sees all|the owner's file manager\nfiles: fine|no\nufw|\n")
        self.assertEqual(got[0], ("ACCEPTED", "container: files sees all of /mnt/storage (the owner's file manager)"))
        self.assertEqual(got[1:], found[1:])          # no reason, no acceptance

    @unittest.skipIf(os.name == "nt", "file modes")
    def test_a_closed_folder_protects_an_open_file(self):
        with tempfile.TemporaryDirectory(dir="/tmp") as d:
            os.chmod(d, 0o755)
            os.mkdir(d + "/svc")
            path = d + "/svc/.env"
            open(path, "w").close()
            os.chmod(path, 0o644)
            os.chmod(d + "/svc", 0o755)
            self.assertTrue(audit.open_to_others(path))
            os.chmod(d + "/svc", 0o700)
            self.assertFalse(audit.open_to_others(path))
            os.chmod(d + "/svc", 0o755)
            os.chmod(path, 0o640)
            self.assertFalse(audit.open_to_others(path))


if __name__ == "__main__":
    unittest.main()
