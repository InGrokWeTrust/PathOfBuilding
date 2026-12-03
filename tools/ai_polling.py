"""Bounded adaptive polling of the private mailbox, not the trade API."""
import subprocess
import time

from ai_trade_mailbox import ID, MAX_REQUEST, read_local

FAST_SECONDS = 5
IDLE_SECONDS = 30
BURST_SECONDS = 60
ACTIVE = frozenset({"staged", "awaiting_pob"})
LOCAL_WAIT = ACTIVE | {"awaiting_manual_approval", "awaiting_manual_trade"}


class AdaptivePolling:
    """Warm on launch, new active work and completion; never extend indefinitely
    just because a request is still pending. Errors retain exponential backoff.
    """
    def __init__(self, now):
        self.until = now + BURST_SECONDS
        self.previous = None

    def delay(self, state, failures, now):
        if failures:
            self.until = now
            self.previous = None
            return min(300, 30 * 2 ** min(failures - 1, 4))
        if ((state in ACTIVE and self.previous not in ACTIVE)
                or (state == "returned" and self.previous in LOCAL_WAIT)):
            self.until = now + BURST_SECONDS
        self.previous = state
        if state in {"awaiting_manual_approval", "awaiting_manual_trade",
                     "opt_in_missing", "request_conflict", "unknown"}:
            return IDLE_SECONDS
        return FAST_SECONDS if now < self.until else IDLE_SECONDS


def local_result_path(root):
    """Only inspect the bounded, already staged local request identity."""
    try:
        job = read_local(root / "request.json", MAX_REQUEST)
        rid = job.get("id") if isinstance(job, dict) else None
        if isinstance(rid, str) and ID.fullmatch(rid):
            return root / ("result-" + rid + ".json")
    except Exception:
        # This is a scheduling hint only; normal cycle validates all data.
        pass
    return None


def wait_for_cycle(process, root, state, failures, delay, clock=time.monotonic):
    """Wake promptly for a newly available local result, without remote calls
    or a second mailbox session. Do not shorten any failure backoff.
    """
    result = local_result_path(root) if not failures and state in LOCAL_WAIT else None
    if result is None:
        try:
            process.wait(timeout=delay)
        except subprocess.TimeoutExpired:
            pass
        return
    deadline = clock() + delay
    while process.poll() is None:
        remaining = deadline - clock()
        if remaining <= 0:
            return
        try:
            process.wait(timeout=min(1, remaining))
            return
        except subprocess.TimeoutExpired:
            pass
        if result.is_file():
            return
