"""Tests for tools/build_sync.py. Run from the repository root:
    python3 -m unittest discover -s tests
All book text here is made up for the tests.
"""
import json
import os
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
import build_sync  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))

OPF = """<?xml version="1.0"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <manifest>
    <item id="b" href="text/b.xhtml" media-type="application/xhtml+xml"/>
    <item id="a" href="text/a.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="b"/><itemref idref="a"/></spine>
</package>"""

CHAPTER_B = """<html><head><style>p {color: red}</style></head><body>
<h1>One</h1><p>It was a dark night.</p><p>She said, “Why?”</p>
<script>var x = "not text";</script></body></html>"""

CHAPTER_A = "<html><body><div><p>The end.</p></div></body></html>"


def make_epub(path):
    with zipfile.ZipFile(path, "w") as z:
        z.writestr("mimetype", "application/epub+zip")
        z.writestr("OEBPS/content.opf", OPF)
        z.writestr("OEBPS/text/b.xhtml", CHAPTER_B)
        z.writestr("OEBPS/text/a.xhtml", CHAPTER_A)


class EpubTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.epub = os.path.join(self.tmp, "book.epub")
        make_epub(self.epub)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def test_paragraphs_follow_spine_and_skip_code(self):
        self.assertEqual(build_sync.epub_paragraphs(self.epub),
                         ["One", "It was a dark night.", "She said, “Why?”", "The end."])

    def test_book_words_drop_punctuation_only(self):
        self.assertEqual(build_sync.book_words(["A — b.", "..."]), ["A", "b."])


class NormTest(unittest.TestCase):
    def test_norm(self):
        self.assertEqual(build_sync.norm("“Don’t!”"), "dont")
        self.assertEqual(build_sync.norm("Café,"), "cafe")
        self.assertEqual(build_sync.norm("—"), "")


class AlignTest(unittest.TestCase):
    def test_matched_words_take_asr_times_and_gaps_are_filled(self):
        book = ["the", "cat", "sat", "on", "the", "mat"]
        asr = [("The", 1.0, 1.2), ("cat", 1.3, 1.5), ("sad", 1.6, 1.8),
               ("on", 2.0, 2.1), ("the", 2.2, 2.3), ("mat.", 2.4, 2.6)]
        times, matched = build_sync.align(book, asr)
        self.assertEqual(matched, 5)
        self.assertEqual(times, [1.0, 1.3, 1.3, 2.0, 2.2, 2.4])

    def test_leading_gap_takes_first_known_time(self):
        times, matched = build_sync.align(["intro", "hello"], [("hello", 5.0, 5.5)])
        self.assertEqual((times, matched), ([5.0, 5.0], 1))

    def test_times_never_go_back(self):
        times, _ = build_sync.align(["a", "b", "c"], [("a", 3.0, 3.1), ("c", 1.0, 1.1)])
        self.assertEqual(times, sorted(times))

    def test_no_asr_words(self):
        self.assertEqual(build_sync.align(["a", "b"], []), ([0.0, 0.0], 0))


class OutputTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def write_fixture(self):
        words = ["It", "was", "a", "dark", "night.", "She", "said,", "“Why?”"]
        times = [0.5, 0.75, 0.9, 1.0, 1.25, 2.0, 2.25, 2.5]
        build_sync.write_outputs(self.tmp, "book", words, times,
                                 {"words total": 8, "words matched": "8 (100.00%)"})
        return os.path.join(self.tmp, "book")

    def test_files_and_format(self):
        stem = self.write_fixture()
        with open(stem + ".words.txt", encoding="utf-8") as f:
            self.assertEqual(f.read().splitlines()[-1], "“Why?”")
        with open(stem + ".words.bin", "rb") as f:
            data = f.read()
        self.assertEqual(len(data), 8 * 4)
        self.assertEqual(struct.unpack("<8I", data)[:2], (500, 750))
        with open(stem + ".report.txt", encoding="utf-8") as f:
            self.assertIn("words matched: 8 (100.00%)", f.read())

    @unittest.skipUnless(shutil.which("luajit"), "luajit not installed")
    def test_plugin_reads_what_the_builder_writes(self):
        stem = self.write_fixture()
        env = dict(os.environ, ALOUDSYNC_WORDS_FIXTURE=stem)
        r = subprocess.run(["luajit", "tests/lua/run.lua"], cwd=ROOT, env=env,
                           capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr + r.stdout)


class WhisperJsonTest(unittest.TestCase):
    # the shape whisper-cli -ml 1 -sow -oj writes: one word per segment
    DATA = {"transcription": [
        {"offsets": {"from": 0, "to": 170}, "text": ""},
        {"offsets": {"from": 170, "to": 1280}, "text": " [MUSIC"},
        {"offsets": {"from": 1280, "to": 3020}, "text": " PLAYING]"},
        {"offsets": {"from": 3020, "to": 3400}, "text": " It"},
        {"offsets": {"from": 3400, "to": 3600}, "text": " was"},
        {"offsets": {"from": 3600, "to": 3900}, "text": " (sighs)"},
        {"offsets": {"from": 3900, "to": 4200}, "text": " dark."},
    ]}

    def test_words_with_times_from_the_chunk_start(self):
        self.assertEqual(build_sync.parse_whisper_json(self.DATA, 600.0),
                         [["It", 603.02, 603.4], ["was", 603.4, 603.6], ["dark.", 603.9, 604.2]])


class InputsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def touch(self, name):
        path = os.path.join(self.tmp, name)
        open(path, "w").close()
        return path

    def test_any_order(self):
        epub, audio = self.touch("Book.epub"), self.touch("Other.m4b")
        self.assertEqual(build_sync.find_inputs([audio, epub]), (epub, audio))

    def test_audiobook_named_like_the_book(self):
        epub = self.touch("My Book.epub")
        self.touch("my book.txt")
        audio = self.touch("My Book.M4B")
        self.assertEqual(build_sync.find_inputs([epub]), (epub, audio))

    def test_no_audiobook(self):
        epub = self.touch("Book.epub")
        with self.assertRaises(build_sync.InputError):
            build_sync.find_inputs([epub])

    def test_no_epub(self):
        with self.assertRaises(build_sync.InputError):
            build_sync.find_inputs([self.touch("a.m4b")])


@unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg not installed")
class TranscribeChunkTest(unittest.TestCase):
    """A stand-in whisper-cli checks the arguments and writes its JSON."""

    def test_chunk_through_whisper_cli(self):
        tmp = tempfile.mkdtemp()
        try:
            audio = os.path.join(tmp, "a.m4a")
            subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "anullsrc=r=44100:cl=mono",
                            "-t", "3", audio], check=True)
            fake = os.path.join(tmp, "whisper-cli")
            with open(fake, "w") as f:
                f.write("#!/bin/sh\n"
                        "echo \"$@\" > \"%s/args\"\n"
                        "while [ $# -gt 0 ]; do [ \"$1\" = -of ] && out=$2; shift; done\n"
                        "echo '%s' > \"$out.json\"\n" % (tmp, json.dumps(WhisperJsonTest.DATA)))
            os.chmod(fake, 0o755)
            got = build_sync.transcribe_chunk(audio, 60.0, 30, "en", "/models/m.bin", whisper=fake)
            self.assertEqual(got[0], ["It", 63.02, 63.4])
            with open(os.path.join(tmp, "args")) as f:
                args = f.read().split()
            for flag in ("-ml", "-sow", "-oj", "-np"):
                self.assertIn(flag, args)
            self.assertEqual(args[args.index("-m") + 1], "/models/m.bin")
            self.assertEqual(args[args.index("-l") + 1], "en")
            with open(fake, "w") as f:
                f.write("#!/bin/sh\necho 'model not found' >&2\nexit 3\n")
            with self.assertRaisesRegex(RuntimeError, "model not found"):
                build_sync.transcribe_chunk(audio, 0.0, 30, "en", "/models/m.bin", whisper=fake)
        finally:
            shutil.rmtree(tmp)


class TranscribeCacheTest(unittest.TestCase):
    def test_cached_chunks_need_no_model(self):
        tmp = tempfile.mkdtemp()
        try:
            for off, words in ((0, [["a", 0.1, 0.2]]), (60, [["b", 61.0, 61.5]])):
                with open(os.path.join(tmp, "chunk_%06d.json" % off), "w") as f:
                    json.dump(words, f)
            got = build_sync.transcribe("unused.m4b", "/no/model.bin", "en", tmp,
                                        chunk_minutes=1, duration=90.0)
            self.assertEqual(got, [("a", 0.1, 0.2), ("b", 61.0, 61.5)])
        finally:
            shutil.rmtree(tmp)


if __name__ == "__main__":
    unittest.main()
