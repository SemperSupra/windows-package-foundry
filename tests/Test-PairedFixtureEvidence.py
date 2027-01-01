#!/usr/bin/env python3
"""Verify only the disposable synthetic Chocolatey fixture's artifact, never promotion.

No install, extraction, network or third-party dependency. Expected bindings come
from the reviewed source and observed run/checkout, not from the artifact itself.
"""
import argparse
import hashlib
import io
import json
from pathlib import Path
import re
import stat
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

SCOPE = "synthetic-local-chocolatey-fixture-test-only"
VERDICT = "synthetic-lifecycle-passed-not-promotion"
VERSIONS = [f"1.{i}.0" for i in range(6)]
CHECKS = (
    "initialInstall", "busyDeferralBothMembers", "offlineMissingCorruptRefusal",
    "repeatUpgrade", "explicitDowngrade", "healthFailureRollback",
    "restartPersistentQuarantine", "damagedHistoryRefusal",
    "interruptionAfterCompleteInstallRecovery", "laterUpgrade", "uninstallCleanup",
)
RUNNERS = {"windows-2022", "windows-2025"}
HEX40 = re.compile(r"[0-9a-f]{40}")
HEX64 = re.compile(r"[0-9a-f]{64}")
FIXTURE_ID = re.compile(r"foundry-pair-fixture-[0-9a-f]{10}")
MAX_BYTES = 2 * 1024 * 1024
TOOLS = {"tools/first.exe", "tools/second.exe",
         "tools/first.exe.ignore", "tools/second.exe.ignore"}


def need(condition, message):
    if not condition:
        raise ValueError(message)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def read_small(path):
    need(path.is_file() and not path.is_symlink() and path.stat().st_size <= MAX_BYTES,
         "unexpected file type or size")
    return path.read_bytes()


def unique_object(items):
    result = {}
    for key, value in items:
        need(key not in result, "duplicate JSON key")
        result[key] = value
    return result


def exact_keys(obj, names, message):
    need(isinstance(obj, dict) and set(obj) == set(names), message)


def no_namespace(name):
    return name.rsplit("}", 1)[-1]


def verify_package(data, subject, package_id):
    need(sha(data) == subject["sha256"], "nupkg hash mismatch")
    with zipfile.ZipFile(io.BytesIO(data)) as package:
        members = package.infolist()
        names = [entry.filename for entry in members]
        need(len(names) <= 16 and len(names) == len(set(n.casefold() for n in names)),
             "duplicate/extra package members")
        need(sum(entry.file_size for entry in members) <= MAX_BYTES, "package expanded size")
        manifest = package_id + ".nuspec"
        need(manifest in names and TOOLS.issubset(names), "missing package manifest or payload")
        for entry in members:
            n = entry.filename
            need(entry.orig_filename == n, "ambiguous ZIP member name")
            need(not entry.is_dir() and not (entry.flag_bits & 1) and not (entry.external_attr & 0x10),
                 "unexpected ZIP entry")
            if entry.create_system == 3:
                kind = stat.S_IFMT(entry.external_attr >> 16)
                need(kind in (0, stat.S_IFREG), "nonregular ZIP member")
            # Permit only NuGet container metadata and the four known fixture files.
            need(n in TOOLS or n in {manifest, "[Content_Types].xml", "_rels/.rels"} or
                 re.fullmatch(r"package/services/metadata/core-properties/[0-9a-fA-F-]+\.psmdcp", n),
                 "unexpected package member")
        xml = ET.fromstring(package.read(manifest))
        need(no_namespace(xml.tag) == "package", "invalid nuspec root")
        metadata = [e for e in xml if no_namespace(e.tag) == "metadata"]
        need(len(metadata) == 1, "invalid nuspec metadata")
        def field(name):
            values = [e.text for e in metadata[0] if no_namespace(e.tag) == name]
            need(len(values) == 1, "missing or duplicate nuspec field")
            return values[0]
        need(field("id") == package_id and field("version") == subject["version"],
             "nuspec ID/version mismatch")
        need(field("authors") == "Fixture" and
             field("description") == "Temporary local pair for hosted lifecycle validation only.",
             "nuspec not declared synthetic")
        need(not any(no_namespace(e.tag) == "dependencies" and len(e) for e in metadata[0]),
             "unexpected package dependencies")
        for name in ("first.exe", "second.exe"):
            need(sha(package.read("tools/" + name)) == subject["binaries"][name],
                 "packaged binary hash mismatch")
            need(package.read("tools/" + name + ".ignore") == b"", "invalid ignore marker")


def verify(root, head, checkout, run_id, runner, script_sha):
    need(HEX40.fullmatch(head) and HEX40.fullmatch(checkout) and
         re.fullmatch(r"[0-9]+", run_id) and runner in RUNNERS and HEX64.fullmatch(script_sha),
         "invalid expected run binding")
    receipt = json.loads(read_small(root / "fixture-receipt.json").decode("utf-8-sig"),
                         object_pairs_hook=unique_object)
    exact_keys(receipt, ("schemaVersion", "scope", "packageId", "headSha", "checkoutSha",
                         "runId", "runner", "scriptSha256", "packages", "checks", "verdict"),
               "receipt keys")
    need(type(receipt["schemaVersion"]) is int and receipt["schemaVersion"] == 1 and
         receipt["scope"] == SCOPE and receipt["verdict"] == VERDICT,
         "not synthetic fixture receipt")
    need((receipt["headSha"], receipt["checkoutSha"], receipt["runId"],
          receipt["runner"], receipt["scriptSha256"]) ==
         (head, checkout, run_id, runner, script_sha), "run/source binding mismatch")
    package_id = receipt["packageId"]
    need(isinstance(package_id, str) and FIXTURE_ID.fullmatch(package_id), "nonfixture package ID")
    need(receipt["checks"] == dict.fromkeys(CHECKS, "passed"), "missing/failed lifecycle check")
    subjects = receipt["packages"]
    need(isinstance(subjects, list) and len(subjects) == len(VERSIONS), "wrong package set")
    expected = {"fixture-receipt.json", "TEST-FIXTURE-ONLY.txt"}
    need("SYNTHETIC TEST ONLY." in read_small(root / "TEST-FIXTURE-ONLY.txt").decode("utf-8-sig"),
         "missing fixture warning")
    for subject, version in zip(subjects, VERSIONS):
        exact_keys(subject, ("version", "file", "sha256", "binaries"), "subject keys")
        filename = f"{package_id}.{version}.nupkg"
        need(subject["version"] == version and subject["file"] == filename and
             isinstance(subject["sha256"], str) and HEX64.fullmatch(subject["sha256"]),
             "subject identity/hash")
        exact_keys(subject["binaries"], ("first.exe", "second.exe"), "binary keys")
        need(all(isinstance(h, str) and HEX64.fullmatch(h) for h in subject["binaries"].values()),
             "invalid binary hash")
        expected.add(filename)
        verify_package(read_small(root / filename), subject, package_id)
    need({p.name for p in root.iterdir()} == expected, "unexpected artifact member")
    return {"scope": SCOPE, "headSha": head, "checkoutSha": checkout, "runId": run_id,
            "runner": runner, "scriptSha256": script_sha, "packageCount": len(subjects), "binaryCount": 2 * len(subjects),
            "verdict": "fixture-bytes-and-semantics-verified-not-promotion"}


# Invented in-memory verifier exercise: not a real package build or lifecycle.
BINDINGS = ("a"*40, "b"*40, "123", "windows-2022", "c"*64)
ID = "foundry-pair-fixture-0123456789"


def materialize_test(root):
    subjects = []
    for version in VERSIONS:
        data = io.BytesIO()
        binary = {name: (name + version).encode() for name in ("first.exe", "second.exe")}
        with zipfile.ZipFile(data, "w") as archive:
            archive.writestr(ID + ".nuspec", f"<package><metadata><id>{ID}</id><version>{version}</version><authors>Fixture</authors><description>Temporary local pair for hosted lifecycle validation only.</description></metadata></package>")
            for name, payload in binary.items():
                archive.writestr("tools/" + name, payload)
                archive.writestr("tools/" + name + ".ignore", b"")
        filename = f"{ID}.{version}.nupkg"
        (root / filename).write_bytes(data.getvalue())
        subjects.append({"version": version, "file": filename, "sha256": sha(data.getvalue()),
                         "binaries": {name: sha(payload) for name, payload in binary.items()}})
    receipt = dict(zip(("headSha", "checkoutSha", "runId", "runner", "scriptSha256"), BINDINGS))
    receipt.update(schemaVersion=1, scope=SCOPE, packageId=ID, packages=subjects,
                   checks=dict.fromkeys(CHECKS, "passed"), verdict=VERDICT)
    (root / "fixture-receipt.json").write_text(json.dumps(receipt), encoding="utf-8")
    (root / "TEST-FIXTURE-ONLY.txt").write_text("SYNTHETIC TEST ONLY.", encoding="utf-8")


class Tests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        materialize_test(self.root)

    def verify(self, bindings=BINDINGS):
        return verify(self.root, *bindings)

    def mutate_receipt(self, callback):
        path = self.root / "fixture-receipt.json"
        value = json.loads(path.read_text())
        callback(value)
        path.write_text(json.dumps(value))

    def patch_zip(self, callback):
        version = VERSIONS[0]
        path = self.root / f"{ID}.{version}.nupkg"
        with zipfile.ZipFile(path) as old:
            entries = {name: old.read(name) for name in old.namelist()}
        callback(entries)
        with zipfile.ZipFile(path, "w") as new:
            for name, data in entries.items():
                new.writestr(name, data)
        self.mutate_receipt(lambda doc: doc["packages"][0].update(sha256=sha(path.read_bytes())))

    def test_positive(self):
        self.assertEqual(self.verify()["packageCount"], 6)

    def test_run_checkout_drift(self):
        for i in range(5):
            wrong = list(BINDINGS)
            wrong[i] = ("f"*40, "e"*40, "456", "windows-2025", "d"*64)[i]
            with self.subTest(binding=i), self.assertRaises(ValueError):
                self.verify(wrong)

    def test_duplicate_json(self):
        path = self.root / "fixture-receipt.json"
        path.write_text('{"scope":"wrong",' + path.read_text()[1:])
        with self.assertRaises(ValueError): self.verify()

    def test_wrong_version_rehashed(self):
        self.patch_zip(lambda e: e.update({ID+".nuspec": e[ID+".nuspec"].replace(b"1.0.0", b"1.9.9")}))
        with self.assertRaises(ValueError): self.verify()

    def test_wrong_id_rehashed(self):
        self.patch_zip(lambda e: e.update({ID+".nuspec": e[ID+".nuspec"].replace(ID.encode(), b"real-product")}))
        with self.assertRaises(ValueError): self.verify()

    def test_changed_binary_rehashed(self):
        self.patch_zip(lambda e: e.update({"tools/first.exe": b"changed"}))
        with self.assertRaises(ValueError): self.verify()

    def test_unexpected_package_member_rehashed(self):
        self.patch_zip(lambda e: e.update({"tools/chocolateyInstall.ps1": b"not fixture"}))
        with self.assertRaises(ValueError): self.verify()

    def test_symlink_encoded_member_rehashed(self):
        path = self.root / f"{ID}.1.0.0.nupkg"
        with zipfile.ZipFile(path) as old:
            entries = {name: old.read(name) for name in old.namelist()}
        with zipfile.ZipFile(path, "w") as new:
            for name, data in entries.items():
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                if name == "tools/first.exe":
                    entry.external_attr = (stat.S_IFLNK | 0o777) << 16
                new.writestr(entry, data)
        self.mutate_receipt(lambda doc: doc["packages"][0].update(sha256=sha(path.read_bytes())))
        with self.assertRaises(ValueError): self.verify()

    def test_directory_attribute_rehashed(self):
        path = self.root / f"{ID}.1.0.0.nupkg"
        with zipfile.ZipFile(path) as old:
            entries = {name: old.read(name) for name in old.namelist()}
        with zipfile.ZipFile(path, "w") as new:
            for name, data in entries.items():
                entry = zipfile.ZipInfo(name)
                entry.create_system = 0
                if name == "tools/first.exe":
                    entry.external_attr = 0x10
                new.writestr(entry, data)
        self.mutate_receipt(lambda doc: doc["packages"][0].update(sha256=sha(path.read_bytes())))
        with self.assertRaises(ValueError): self.verify()

    def test_nul_suffix_rehashed(self):
        path = self.root / f"{ID}.1.0.0.nupkg"
        with zipfile.ZipFile(path) as old:
            entries = {name: old.read(name) for name in old.namelist()}
        with zipfile.ZipFile(path, "w") as new:
            for name, data in entries.items():
                new.writestr(name + "Xshadow" if name == "tools/first.exe" else name, data)
        data = path.read_bytes()
        # Change the same-length name in the local and central ZIP headers.
        self.assertEqual(data.count(b"tools/first.exeXshadow"), 2)
        path.write_bytes(data.replace(b"tools/first.exeXshadow", b"tools/first.exe\x00shadow"))
        self.mutate_receipt(lambda doc: doc["packages"][0].update(sha256=sha(path.read_bytes())))
        with self.assertRaises(ValueError): self.verify()

    def test_zip_digest_change(self):
        path = self.root / f"{ID}.1.0.0.nupkg"
        path.write_bytes(path.read_bytes() + b"changed")
        with self.assertRaises(ValueError): self.verify()

    def test_extra_member(self):
        (self.root / "other.exe").write_bytes(b"bad")
        with self.assertRaises(ValueError): self.verify()

    def test_absent_check(self):
        self.mutate_receipt(lambda e: e["checks"].pop("uninstallCleanup"))
        with self.assertRaises(ValueError): self.verify()

    def test_claimed_approval(self):
        self.mutate_receipt(lambda e: e.update(verdict="approved"))
        with self.assertRaises(ValueError): self.verify()

    def test_missing_warning(self):
        (self.root / "TEST-FIXTURE-ONLY.txt").write_text("not a warning")
        with self.assertRaises(ValueError): self.verify()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", type=Path)
    parser.add_argument("--self-test", action="store_true")
    parser.add_argument("--head")
    parser.add_argument("--checkout")
    parser.add_argument("--run-id")
    parser.add_argument("--runner")
    parser.add_argument("--script-sha256")
    args = parser.parse_args()
    if args.self_test:
        suite = unittest.defaultTestLoader.loadTestsFromTestCase(Tests)
        return 0 if unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful() else 1
    if not all((args.root, args.head, args.checkout, args.run_id, args.runner, args.script_sha256)):
        parser.error("root and all five independently observed bindings are required")
    try:
        print(json.dumps(verify(args.root, args.head, args.checkout, args.run_id,
                                args.runner, args.script_sha256), sort_keys=True))
    except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile, ET.ParseError) as error:
        print("DENIED: " + str(error))
        return 2
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
