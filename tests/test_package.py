"""Tests for tools/package.py. Run from the repository root:
    python3 -m unittest discover -s tests
"""
import os
import shutil
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
import package  # noqa: E402


class PackageTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.data = os.path.join(self.tmp, "data")
        os.makedirs(self.data)
        for ext in ("words.txt", "words.bin", "report.txt"):
            with open(os.path.join(self.data, "My Book." + ext), "w") as f:
                f.write("x")
        self.ffmpeg = os.path.join(self.tmp, "ffmpeg-armhf")
        with open(self.ffmpeg, "w") as f:
            f.write("bin")
        self.out = os.path.join(self.tmp, "out.zip")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def entries(self):
        with zipfile.ZipFile(self.out) as z:
            return {i.filename: (i.external_attr >> 16) & 0o777 for i in z.infolist()}

    def test_plugin_only(self):
        package.build(self.out)
        names = self.entries()
        plugin = "koreader/plugins/aloudsync.koplugin/"
        for f in ("main.lua", "_meta.lua", "aloudplayer.sh", "aloudsync_text.lua",
                  "aloudsync_clock.lua", "aloudsync_l10n.lua"):
            self.assertIn(plugin + f, names)
        self.assertEqual(names[plugin + "aloudplayer.sh"], 0o755)
        self.assertFalse(any(n.startswith("aloud/") for n in names))

    def test_full_install(self):
        package.build(self.out, ffmpeg=self.ffmpeg, book_data=[self.data])
        names = self.entries()
        self.assertEqual(names["aloud/bin/ffmpeg-armhf"], 0o755)
        for ext in ("words.txt", "words.bin", "report.txt"):
            self.assertIn("koreader/settings/aloudsync/My Book." + ext, names)

    def test_book_data_needs_both_word_files(self):
        os.remove(os.path.join(self.data, "My Book.words.bin"))
        with self.assertRaises(SystemExit):
            package.build(self.out, book_data=[self.data])

    def test_book_data_dir_without_books(self):
        empty = os.path.join(self.tmp, "empty")
        os.makedirs(empty)
        with self.assertRaises(SystemExit):
            package.build(self.out, book_data=[empty])


if __name__ == "__main__":
    unittest.main()
