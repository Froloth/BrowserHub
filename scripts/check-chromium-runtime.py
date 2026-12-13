#!/usr/bin/env python3
"""Offline tests of standalone Chromium release selection and interrupted upgrades."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import chromium_runtime as runtime


def release(arch="arm64", tag=runtime.MINIMUM):
    name = f"ungoogled-chromium_{tag}_{arch}-macos.dmg"
    url = f"https://github.com/{runtime.REPO}/releases/download/{tag}/{name}"
    return dict(
        draft=False,
        prerelease=False,
        tag_name=tag,
        assets=[dict(name=name, size=3, digest="sha256:" + "0" * 64, browser_download_url=url)],
    )


class RuntimeTests(unittest.TestCase):
    def test_architecture(self):
        for arch in ("arm64", "x86_64"):
            self.assertEqual(runtime.select(release(arch), arch, None)[0], runtime.MINIMUM)
        with self.assertRaises(ValueError):
            runtime.select(release(), "x86_64", None)

    def test_reject_untrusted_metadata(self):
        for key, value in (
            ("digest", None),
            ("browser_download_url", "https://example.org/other"),
            ("size", 0),
            ("size", 2**30),
        ):
            invalid = release()
            invalid["assets"][0][key] = value
            with self.assertRaises(ValueError):
                runtime.select(invalid, "arm64", None)
        for flag in ("draft", "prerelease"):
            with self.assertRaises(ValueError):
                runtime.select(dict(release(), **{flag: True}), "arm64", None)

    def test_version_order(self):
        with self.assertRaises(ValueError):
            runtime.select(release(), "arm64", "160.0.0.1-1.1")
        with self.assertRaises(ValueError):
            runtime.select(release(tag="../invalid"), "arm64", None)
        self.assertGreater(runtime.version("160.0.1.10-1.1"), runtime.version("160.0.1.9-1.1"))

    def test_corrupt_image_never_mounted(self):
        def download(url, output, limit):
            output.write_bytes(json.dumps(release()).encode() if url == runtime.LATEST else b"bad")

        with (
            tempfile.TemporaryDirectory() as tmp,
            patch.object(runtime.platform, "machine", return_value="arm64"),
            patch.object(runtime, "download", download),
            patch.object(runtime, "extract") as mount,
        ):
            root = Path(tmp)
            with self.assertRaisesRegex(ValueError, "SHA-256"):
                runtime.install(root)
            mount.assert_not_called()
            self.assertFalse(list((root / "runtimes").iterdir()))


if __name__ == "__main__":
    unittest.main()
