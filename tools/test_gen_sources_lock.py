import hashlib
import io
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from gen_sources_lock import main, verify_url


class SourceVerification(unittest.TestCase):
    def test_rejects_changed_manifest_before_using_entries(self) -> None:
        with patch("urllib.request.urlopen", return_value=io.BytesIO(b"{}")):
            with self.assertRaisesRegex(ValueError, "manifest digest mismatch"):
                main()

    def test_archive_and_member_digests_are_independent(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "release.zip"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("aura.bin", b"stage1")
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
            member = hashlib.sha256(b"stage1").hexdigest()
            url = path.as_uri()
            self.assertEqual(verify_url(url, digest, {"aura.bin": member}), digest)
            with self.assertRaisesRegex(ValueError, "expected"):
                verify_url(url, member, {})
            with self.assertRaisesRegex(ValueError, "wrong digest"):
                verify_url(url, digest, {"aura.bin": digest})
            with self.assertRaisesRegex(ValueError, "expected one"):
                verify_url(url, digest, {"aura.macho": member})
            with zipfile.ZipFile(path, "a") as archive, self.assertWarns(UserWarning):
                archive.writestr("aura.bin", b"stage1")
            with self.assertRaisesRegex(ValueError, "expected one"):
                verify_url(url, hashlib.sha256(path.read_bytes()).hexdigest(), {"aura.bin": member})
