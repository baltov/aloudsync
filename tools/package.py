#!/usr/bin/env python3
"""Build a zip to unpack at the root of the Kindle's storage (/mnt/us).

Usage:
    package.py out.zip [--ffmpeg ffmpeg-armhf] [--book-data DIR ...] [--audio FILE ...]

Contents:
    koreader/plugins/aloudsync.koplugin/   the plugin, always
    aloud/bin/ffmpeg-armhf                 with --ffmpeg (a static ARMv7 hard-float build)
    koreader/settings/aloudsync/NAME.*     with --book-data: every NAME.words.txt and
                                           NAME.words.bin pair (and NAME.report.txt) in DIR
    audiobooks/FILE                        with --audio
"""
import argparse
import glob
import os
import sys
import zipfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
PLUGIN = os.path.join(ROOT, "plugin", "aloudsync.koplugin")
EXECUTABLE = {"aloudplayer.sh", "ffmpeg-armhf"}
STORED = (".m4b", ".m4a", ".mp3", ".ogg", ".opus")


def book_files(data_dir):
    """(path, name in zip) for every book in data_dir; exits if a book is incomplete."""
    stems = {os.path.basename(p)[:-len(".words.txt")]
             for p in glob.glob(os.path.join(data_dir, "*.words.txt"))}
    stems |= {os.path.basename(p)[:-len(".words.bin")]
              for p in glob.glob(os.path.join(data_dir, "*.words.bin"))}
    if not stems:
        sys.exit("no NAME.words.txt / NAME.words.bin in %s" % data_dir)
    out = []
    for stem in sorted(stems):
        for ext, required in (("words.txt", True), ("words.bin", True), ("report.txt", False)):
            path = os.path.join(data_dir, "%s.%s" % (stem, ext))
            if os.path.isfile(path):
                out.append((path, "koreader/settings/aloudsync/%s.%s" % (stem, ext)))
            elif required:
                sys.exit("%s is missing: a book needs both words files" % path)
    return out


def build(out, ffmpeg=None, book_data=(), audio=()):
    items = [(os.path.join(PLUGIN, n), "koreader/plugins/aloudsync.koplugin/" + n)
             for n in sorted(os.listdir(PLUGIN)) if os.path.isfile(os.path.join(PLUGIN, n))]
    if ffmpeg:
        items.append((ffmpeg, "aloud/bin/ffmpeg-armhf"))
    for d in book_data:
        items.extend(book_files(d))
    for a in audio:
        items.append((a, "audiobooks/" + os.path.basename(a)))
    with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
        for path, arc in items:
            info = zipfile.ZipInfo.from_file(path, arc)
            info.external_attr = (0o755 if os.path.basename(arc) in EXECUTABLE else 0o644) << 16
            info.compress_type = zipfile.ZIP_STORED if arc.lower().endswith(STORED) else zipfile.ZIP_DEFLATED
            with open(path, "rb") as src, z.open(info, "w") as dst:
                while True:
                    block = src.read(1 << 20)
                    if not block:
                        break
                    dst.write(block)
    return [arc for _path, arc in items]


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("out")
    ap.add_argument("--ffmpeg", help="static ARMv7 hard-float ffmpeg to include")
    ap.add_argument("--book-data", action="append", default=[], help="folder with NAME.words.* files")
    ap.add_argument("--audio", action="append", default=[], help="audiobook file to include")
    args = ap.parse_args(argv)
    for arc in build(args.out, args.ffmpeg, args.book_data, args.audio):
        print(arc)
    print("%s: %.1f MB" % (args.out, os.path.getsize(args.out) / 1048576))


if __name__ == "__main__":
    main()
