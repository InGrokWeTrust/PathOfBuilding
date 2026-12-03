"""Bounded local manual listing intake; no trade API or network access.

This is a session guard, not listing validation or a recommendation engine.
The existing native Trader rate limiter is intentionally untouched. No retries,
polling, background jobs or external calls are initiated by this module.
"""
from contextlib import contextmanager
import json
from pathlib import Path
import time
from threading import Lock

from ai_trade_approval import consume_manual_approval
from ai_trade_evidence import validate_manual_listing_batch
from ai_trade_mailbox import BridgeError, acquire_mailbox_lock
from ai_trade_search import validate_trade_search_plan

INTAKE_SECONDS = 300
MAX_INTAKE_BYTES = 65536


class _ManualIntake:
    def __init__(self, plan, receipt):
        self._plan = plan
        self._deadline = time.monotonic() + INTAKE_SECONDS
        self._receipt_expiry = receipt["expiresAt"]
        self._receipt_issued = receipt["issuedAt"]
        self._state = "active"
        self._mutex = Lock()

    @property
    def state(self):
        return self._state

    def cancel(self):
        with self._mutex:
            if self._state == "active":
                self._state = "cancelled"

    def _check(self):
        if self._state != "active":
            raise BridgeError("Manual trade intake is not active.")
        if (time.monotonic() >= self._deadline
                or not self._receipt_issued <= int(time.time()) < self._receipt_expiry):
            self._state = "expired"
            raise BridgeError("Manual trade intake expired; prepare a new approved request.")

    def submit(self, rows):
        """Accept exactly one bounded local batch, including an empty result.

        Returned rows are unvalidated evidence, not market-confirmed offers.
        Any failure is terminal; there is no retry with a consumed approval.
        """
        with self._mutex:
            return self._submit(rows)

    def submit_listings(self, rows):
        """Validate self-reported evidence inside the single-use session."""
        with self._mutex:
            return self._submit(rows, listings=True)

    def _submit(self, rows, listings=False):
        self._check()
        try:
            if (type(rows) is not list or len(rows) > self._plan["maxCandidates"]
                    or any(type(row) is not dict for row in rows)):
                raise BridgeError("Manual listing batch exceeds approved scope.")
            encoded = json.dumps(rows, allow_nan=False, separators=(",", ":")).encode("utf-8")
            if len(encoded) > MAX_INTAKE_BYTES:
                raise BridgeError("Manual listing batch exceeds size limit.")
            detached = json.loads(encoded)
            self._check()
            if listings:
                detached = validate_manual_listing_batch(
                    self._plan, detached, issued_at=self._receipt_issued, now=int(time.time()))
                self._check()
        except (TypeError, ValueError, UnicodeError, RecursionError):
            self._state = "failed"
            raise BridgeError("Invalid manual listing batch.") from None
        except BridgeError:
            if self._state == "active":
                self._state = "failed"
            raise
        self._state = "completed"
        return detached


@contextmanager
def manual_intake(root, plan, league, approved_level, approved_budget, current_level):
    """Hold a separate local session lock and consume exactly one approval.

    The lock does not block the existing PoB mailbox. Callers must use the
    context manager and must not treat a completed batch as validated listings.
    """
    validate_trade_search_plan(plan, league, approved_level, approved_budget)
    snapshot = json.loads(json.dumps(plan, allow_nan=False))
    folder = Path(root) / "trade-intake"
    try:
        folder.mkdir(mode=0o700, exist_ok=True)
        if folder.is_symlink() or not folder.is_dir() or (folder / "mailbox.lock").is_symlink():
            raise OSError("Invalid local intake storage.")
        lock = acquire_mailbox_lock(folder)
    except (OSError, BridgeError):
        raise BridgeError("Manual trade intake busy or unavailable.") from None
    try:
        receipt = consume_manual_approval(root, snapshot, league, approved_level,
                                          approved_budget, current_level)
        session = _ManualIntake(snapshot, receipt)
        try:
            yield session
        finally:
            session.cancel()
    finally:
        lock.close()
