"""Opt-in, source-only fast-forward updates after the quiet PoB session closes."""
import csv
import os
import re
import subprocess
import tempfile
import time

BRANCH = "feature/ai-trade-bridge"
ORIGIN = "https://github.com/InGrokWeTrust/PathOfBuilding.git"
ORIGINS = {ORIGIN, ORIGIN[:-4]}
SHA = re.compile(r"[0-9a-f]{40}")
SOURCE = re.compile(r"(?:src/[A-Za-z0-9_./ -]+\.lua|tools/(?:ai_|test_ai_)[A-Za-z0-9_]+\.py)")
PROCESSES = {"path{space}of{space}building.exe", "path of building.exe", "pathofbuilding.exe"}


class UpdateError(Exception):
    pass


def run(args, cwd, timeout=15):
    return subprocess.run(
        args, cwd=str(cwd), capture_output=True, text=True,
        encoding="utf-8", errors="replace", timeout=timeout,
        stdin=subprocess.DEVNULL,
        creationflags=subprocess.CREATE_NO_WINDOW if os.name == "nt" else 0,
        env={**os.environ, "GIT_TERMINAL_PROMPT": "0", "GCM_INTERACTIVE": "Never"},
    )


def git(root, *args, timeout=15):
    result = run(["git", *args], root, timeout)
    if result.returncode:
        raise UpdateError("git_command_failed")
    return result.stdout


def clean_checkout(root):
    if git(root, "symbolic-ref", "--short", "HEAD").strip() != BRANCH:
        raise UpdateError("wrong_branch")
    if git(root, "config", "--get", "remote.origin.url").strip() not in ORIGINS:
        raise UpdateError("wrong_origin")
    if git(root, "status", "--porcelain", "--untracked-files=all"):
        raise UpdateError("local_changes")
    for marker in ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "rebase-merge", "rebase-apply", "sequencer"):
        location = git(root, "rev-parse", "--git-path", marker).strip()
        from pathlib import Path
        if (root / Path(location)).exists():
            raise UpdateError("git_operation_in_progress")


def pob_closed(root):
    if os.name != "nt":
        raise UpdateError("unsupported_platform")
    result = run(["tasklist", "/FO", "CSV", "/NH"], root)
    if result.returncode or not result.stdout.strip():
        raise UpdateError("process_check_failed")
    rows = list(csv.reader(result.stdout.splitlines()))
    if not rows or any(len(row) != 5 or not row[1].isdigit() for row in rows):
        raise UpdateError("process_check_failed")
    if any(row[0].casefold() in PROCESSES for row in rows):
        raise UpdateError("pob_still_running")


def wait_for_pob_close(root, timeout=20, interval=1):
    """Allow transient process teardown; never bypass or kill a running process."""
    deadline = time.monotonic() + timeout
    while True:
        try:
            pob_closed(root)
            return
        except UpdateError as exc:
            if str(exc) != "pob_still_running":
                raise
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise
            time.sleep(min(interval, remaining))


def allowed_paths(paths):
    return bool(paths) and all(
        SOURCE.fullmatch(path) and all(part not in ("", ".", "..") for part in path.split("/"))
        for path in paths
    )


def update_after_close(bridge_root, root):
    if not (bridge_root / "auto-update.enabled").is_file():
        return "disabled"
    try:
        wait_for_pob_close(root)
        clean_checkout(root)
        old = git(root, "rev-parse", "HEAD").strip()
        if not SHA.fullmatch(old):
            raise UpdateError("invalid_head")
        # Fixed repository/branch only; mailbox requests cannot supply commands or URLs.
        git(root, "fetch", "--no-tags", "--no-recurse-submodules", ORIGIN,
            "refs/heads/" + BRANCH, timeout=45)
        target = git(root, "rev-parse", "FETCH_HEAD^{commit}").strip()
        if not SHA.fullmatch(target):
            raise UpdateError("invalid_target")
        if target == old:
            return "up_to_date"
        if run(["git", "merge-base", "--is-ancestor", old, target], root).returncode:
            raise UpdateError("not_fast_forward")
        paths = git(root, "diff", "--name-only", "--no-renames", "-z", old, target).rstrip("\0").split("\0")
        if not allowed_paths(paths):
            raise UpdateError("unsupported_paths")
        # Reject symlinks and submodule entries, even at an allowed filename.
        for path in paths:
            entry = git(root, "ls-tree", target, "--", path).strip()
            if entry and not entry.startswith(("100644 blob ", "100755 blob ")):
                raise UpdateError("unsupported_file_type")
        # Recheck immediately before applying. Keep a recovery ref; never reset user files.
        pob_closed(root)
        clean_checkout(root)
        if git(root, "rev-parse", "HEAD").strip() != old:
            raise UpdateError("head_changed")
        git(root, "update-ref", "refs/pob-ai/previous", old)
        with tempfile.TemporaryDirectory(prefix="pob-ai-no-hooks-") as hooks:
            git(root, "-c", "core.hooksPath=" + hooks, "-c", "submodule.recurse=false",
                "merge", "--ff-only", "--no-autostash", "--no-overwrite-ignore", target, timeout=30)
        if git(root, "rev-parse", "HEAD").strip() != target:
            raise UpdateError("head_verification_failed")
        return "updated"
    except UpdateError as exc:
        return str(exc)
    except (OSError, subprocess.SubprocessError, ValueError):
        return "update_unavailable"
