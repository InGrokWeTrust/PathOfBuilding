"""Local native reference receipt cache. No approvals, XML, or market data.

Every hit is checked against the current clean checkout, native archive,
probe source, Python/OS identity and exact input bytes. The current session
receipt is revalidated; original producer provenance is retained separately.
A cache checksum detects corruption, not a hostile local user. The private
local directory is the same trust boundary as the native reference channel.
"""
import hashlib
import json
import os
from pathlib import Path
import platform
import re
import stat
import sys
import tempfile

from ai_reference_probe import MAX_REPORT, git, read_xml, validate_report

FORMAT = 1
MAX_ENTRIES = 128
MAX_FILE = MAX_REPORT + 8192
CACHE_DIR = "reference-calculations-v1"
ENGINE_ENV = "POB_AI_REFERENCE_ENGINE"
REPORT_FIELDS = {"version", "status", "mode", "level", "metrics", "context",
                 "resources", "mechanics", "dependencies"}
RECEIPT_FIELDS = REPORT_FIELDS | {"job", "sourceCommit", "inputBytes",
                                 "inputSHA256", "authoritativeTargets"}
# Exact reviewed blob aliases only; never omit a whole path or wildcard.
# Future display-only changes may be reviewed and explicitly added here.
# Unknown source changes deliberately invalidate the cache.
# V13 exact reviewed equivalents: persisted approval validation and UI/cache
# progress only. Isolated native assessment, data, and report schema unchanged.
REVIEWED_EQUIVALENCE = {
    "src/Modules/AIReferencePersistence.lua": {"2a96625104c586760020135bc6dcc8d9db50fed6": "11d097a6d4f29a0b7b04fba43f4989626941c07a"},
    "src/Classes/TradeQuery.lua": {"92f290cc4729f857ee74c1fce980fc44184f4cfd": "669758397f115091c63c9e2aab3a43b890c05101"},
    "src/Modules/AIReferenceContribution.lua": {"6fa654d59b3bfb83e6cefa703ccbb36ec5b0cbd3": "a5507f0c3a3ecf31bda9b14693a3f9493dc8fedc", "c3d027f58f699b9ecaded81a91033ab486d24bf8": "a5507f0c3a3ecf31bda9b14693a3f9493dc8fedc"},
    "src/Classes/AIOptimiserTab.lua": {"07977081b6c946329d2ec1e5f675f2dc4b7f6e8b": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "e86c59d8e857e24136d95309f97d7fa59472cea8": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "f9b7c286a1c70c3fe7d3a6eea399a32ec7edf48f": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "b0e09d3c759346da495b154c0bb82cd0f32be520": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "798f17b264fea08227d1e8d2afc42f4bab46b71d": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "64eab33cbbdf0f328895240cf182f0c55742039a": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "21fa01aa74bdea877e54f97e5d0f9cbcbd9081ae": "b19e537f8946daf6f6e146191c271eca6f1d3ed1", "40012242f8532b9ae5a4f21f791109c6e552bce3": "b19e537f8946daf6f6e146191c271eca6f1d3ed1"},
    "src/Modules/AIReferenceMarket.lua": {"cce0dfe111a2d5ab48cf8fefc6e5b68c7cd76738": "fb1ba4c52ba22a87d704f3f9d71f628ea02b950a"},
}
# V14 exact addition: market-only local projection, never native assessment.
REVIEWED_ADDITIONS = {"src/Modules/AIReferenceEconomy.lua": "2cda839509c61ee3b4926b5652c8f7f47ca1792c", "src/Modules/AIReferenceComparable.lua": "cf3728d313b41cad013f3ecc57c84c55bf366ec6", "src/Modules/AIReferenceAcquisition.lua": "61cc03a7d6f03c50316abc06838cb72915ee310a", "src/Modules/AIReferenceAlternatives.lua": "243d676b96400e7e5623a4133c6b12d1144d7020", "src/Modules/AIReferenceModifiers.lua": "ab893c2e13e3a2f99b48f3e0b8d4ee85e2f77a26"}
# V16 exact market display and aggregate context projection only.
REVIEWED_ADDITION_EQUIVALENCE = {"src/Modules/AIReferenceEconomy.lua": {"1d5b20264fd5b077e775fc339b5e606e219f1078": "2cda839509c61ee3b4926b5652c8f7f47ca1792c", "7c85fb3c8ae81cd8e1558175c78a26adc00e60f9": "2cda839509c61ee3b4926b5652c8f7f47ca1792c"}}


def digest(data):
    return hashlib.sha256(data).hexdigest()


def hex_value(value, count):
    return isinstance(value, str) and re.fullmatch(r"[0-9a-f]{%d}" % count, value) is not None


def encode(value):
    return json.dumps(value, sort_keys=True, ensure_ascii=True,
                      allow_nan=False, separators=(",", ":")).encode("ascii")


def unique(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError("duplicate")
        out[k] = v
    return out


def bad_constant(_):
    raise ValueError("nonfinite")


def engine_identity(checkout, commit):
    """Hash every staged native path, mode, blob and probe input.

    Git archive includes source, runtime and manifest. Root attributes can
    affect export; all tracked attributes are included, even outside src.
    Unknown changes, dirty sources or malformed manifests fail closed.
    """
    checkout = Path(checkout)
    if not hex_value(commit, 40) or git(checkout, "rev-parse", "HEAD").strip() != commit.encode():
        raise ValueError("source_commit")
    if git(checkout, "status", "--porcelain", "--untracked-files=no"):
        raise ValueError("source_dirty")
    raw = git(checkout, "ls-tree", "-r", "-z", commit)
    if not 0 < len(raw) <= 32*1024*1024:
        raise ValueError("manifest")
    rows, paths = [], set()
    for row in raw.split(b"\0"):
        if not row:
            continue
        header, name = row.split(b"\t", 1)
        mode, kind, oid = header.decode("ascii").split(" ")
        path = name.decode("utf-8")
        if not (path.startswith(("src/", "runtime/")) or path in
                ("manifest.xml", "tools/ai_reference_probe.py", ".gitattributes")
                or path.endswith("/.gitattributes")):
            continue
        if kind != "blob" or mode not in ("100644", "100755") or not hex_value(oid, 40):
            raise ValueError("manifest")
        if path.casefold() in paths:
            raise ValueError("manifest")
        paths.add(path.casefold())
        if mode=="100644" and REVIEWED_ADDITIONS.get(path)==REVIEWED_ADDITION_EQUIVALENCE.get(path,{}).get(oid,oid):
            continue
        canonical = REVIEWED_EQUIVALENCE.get(path, {}).get(oid, oid)
        if not hex_value(canonical, 40):
            raise ValueError("manifest")
        rows.append((path, mode, canonical))
    required = {"manifest.xml", "tools/ai_reference_probe.py", "runtime/lua51.dll",
                "src/modules/aireferenceworker.lua"}
    if not required <= paths:
        raise ValueError("manifest")
    # The isolated worker is a Python child; interpreter upgrades are relevant.
    # Hash exact probe bytes and the interpreter, not only reported versions.
    exe = Path(sys.executable)
    if exe.stat().st_size > 128*1024*1024:
        raise ValueError("interpreter")
    host = {"python": sys.version, "implementation": platform.python_implementation(),
            "machine": platform.machine(), "os": platform.version(),
            "executable": digest(exe.read_bytes())}
    return digest(encode({"format": FORMAT, "files": sorted(rows), "host": host}))


def regular(path):
    """Reject links and Windows reparse points at the cache boundary."""
    st = path.lstat()
    return (stat.S_ISREG(st.st_mode) and not path.is_symlink()
            and not getattr(st, "st_file_attributes", 0) & 0x400)


def checked_directory(path):
    path.mkdir(exist_ok=True)
    st = path.lstat()
    if (not stat.S_ISDIR(st.st_mode) or path.is_symlink()
            or getattr(st, "st_file_attributes", 0) & 0x400):
        raise ValueError("cache_directory")


def report_from_receipt(value, raw, commit, job):
    if (type(value) is not dict or set(value) != RECEIPT_FIELDS
            or type(value["job"]) is not int or value["job"] != job
            or value["sourceCommit"] != commit or value["authoritativeTargets"] is not False
            or type(value["inputBytes"]) is not int or value["inputBytes"] != len(raw)
            or value["inputSHA256"] != digest(raw)):
        raise ValueError("receipt_identity")
    return validate_report({k: value[k] for k in REPORT_FIELDS})


class CalculationCache:
    def __init__(self, root, checkout, commit, *, identity=engine_identity):
        self.directory = Path(root) / CACHE_DIR
        self.checkout = Path(checkout)
        self.commit = commit
        self.identity = identity
        checked_directory(self.directory)
        self.engine = identity(self.checkout, commit)
        if not hex_value(self.engine, 64):
            raise ValueError("engine")

    def current(self):
        return self.identity(self.checkout, self.commit) == self.engine

    def key(self, raw):
        return digest(encode({"engine": self.engine, "inputSHA256": digest(raw),
                              "inputBytes": len(raw), "format": FORMAT}))

    def read(self, raw, job):
        path = self.directory / (self.key(raw) + ".json")
        try:
            if not regular(path):
                return None
            with path.open("rb") as f:
                data = f.read(MAX_FILE+1)
            if not 0 < len(data) <= MAX_FILE:
                return None
            obj = json.loads(data, object_pairs_hook=unique, parse_constant=bad_constant)
            if type(obj) is not dict or set(obj) != {"payload", "checksum"}:
                return None
            value = obj["payload"]
            if digest(encode(value)) != obj["checksum"] or type(value) is not dict or set(value) != {
                    "format", "engine", "inputSHA256", "inputBytes", "producerCommit", "report"}:
                return None
            if (type(value["format"]) is not int or value["format"] != FORMAT
                    or value["engine"] != self.engine or value["inputSHA256"] != digest(raw)
                    or type(value["inputBytes"]) is not int or value["inputBytes"] != len(raw)
                    or not hex_value(value["producerCommit"],40)):
                return None
            report = validate_report(value["report"])
            if report["status"] != "probe_ok":
                return None
            # Report is diagnostics only, not a target approval. Preserve origin
            # in the explicit cache evidence, rather than claiming a new run.
            result = {**report, "job":job, "sourceCommit":self.commit,
                      "inputBytes":len(raw), "inputSHA256":digest(raw),
                      "authoritativeTargets":False,
                      "cacheEvidence":{"version":1,"engine":self.engine,
                                       "producerCommit":value["producerCommit"]}}
            return result if len(encode(result)) <= MAX_REPORT else None
        except Exception:
            return None

    def save(self, raw, job, receipt):
        report = report_from_receipt(receipt, raw, self.commit, job)
        if report["status"] != "probe_ok":
            return
        value = {"format":FORMAT,"engine":self.engine,"inputSHA256":digest(raw),
                 "inputBytes":len(raw),"producerCommit":self.commit,"report":report}
        data = encode({"payload":value,"checksum":digest(encode(value))})
        if len(data) > MAX_FILE:
            return
        path = self.directory / (self.key(raw)+".json")
        if path.exists() and not regular(path):
            return
        draft = None
        try:
            with tempfile.NamedTemporaryFile(dir=self.directory, prefix="draft-", suffix=".tmp",
                                             delete=False) as f:
                draft = Path(f.name)
                f.write(data)
                f.flush()
                os.fsync(f.fileno())
            os.replace(draft,path)
            draft = None
            self.prune()
        finally:
            if draft is not None:
                draft.unlink(missing_ok=True)

    def prune(self):
        files = []
        for p in self.directory.iterdir():
            if re.fullmatch(r"[0-9a-f]{64}\.json",p.name) and regular(p):
                files.append((p.stat().st_mtime_ns,p.name,p))
        for _,_,p in sorted(files)[:-MAX_ENTRIES]:
            p.unlink(missing_ok=True)

    def calculate(self, job, path, commit, fresh):
        """Fall back to native calculation on any cache failure. Never cache failures."""
        try:
            raw = read_xml(path)
            if commit == self.commit and self.current():
                value = self.read(raw,job)
                if value is not None and read_xml(path)==raw and self.current():
                    return value
            else:
                return fresh(job,path,commit)
        except Exception:
            return fresh(job,path,commit)
        result = fresh(job,path,commit)
        try:
            if (result.get("status") == "probe_ok" and read_xml(path)==raw
                    and commit==self.commit and self.current()):
                self.save(raw,job,result)
        except Exception:
            pass
        return result
