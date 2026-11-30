"""The bundled CBDB data carries its licence (#91).

chinesehelper.koplugin/data/cbdb/ (tools/build_cbdb.py): the file's meta names
CC BY-NC-SA 4.0 and the standalone release it was built from, without the old
"do not distribute" line, and LICENSE.txt next to it credits CBDB, names the
licence, the release and its checksum, and lists our changes. Skipped when the
folder is missing (a checkout without the release's data)."""
import os
import sqlite3
import sys
import unittest

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(ROOT, "tools"))
import build_cbdb  # noqa: E402

DB = build_cbdb.DEFAULT_OUT
LICENSE = os.path.join(os.path.dirname(DB), "LICENSE.txt")


@unittest.skipUnless(os.path.exists(DB), "no bundled CBDB data (data/cbdb/)")
class BundledCbdb(unittest.TestCase):
    def setUp(self):
        con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
        self.meta = dict(con.execute("SELECT key, value FROM meta"))
        con.close()

    def test_meta(self):
        m = self.meta
        self.assertEqual(m["cbdb_licence"], "CC BY-NC-SA 4.0")
        self.assertEqual(m["cbdb_release"], build_cbdb.RELEASE)
        self.assertNotIn("do not distribute", m["cbdb_license"])
        self.assertGreater(int(m["cbdb_people"]), 0)

    def test_license_file(self):
        self.assertTrue(os.path.exists(LICENSE), "LICENSE.txt next to the file")
        with open(LICENSE, encoding="utf-8") as f:
            text = f.read()
        for part in ("China Biographical Database (CBDB)", "Harvard University, Academia Sinica and Peking University",
                     "CC BY-NC-SA 4.0", build_cbdb.LICENSE_URI, build_cbdb.RELEASE, self.meta["cbdb_sha256"],
                     build_cbdb.STANDALONE, "Changes made by Chinese helper",
                     f"{int(self.meta['cbdb_people']):,} well-known people"):
            self.assertIn(part, text)


if __name__ == "__main__":
    unittest.main()
