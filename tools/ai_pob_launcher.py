"""Quiet Windows launcher for the custom PoB and its read-only AI mailbox."""
import argparse
import ctypes
import logging
from logging.handlers import RotatingFileHandler
import os
from pathlib import Path
import subprocess
import time

from ai_trade_mailbox import BridgeError, acquire_mailbox_lock, cycle
from ai_bridge_health import HealthReporter, mailbox_state, error_state
from ai_pob_update import update_after_close
from ai_polling import AdaptivePolling, wait_for_cycle
from ai_reference_session import ReferenceSession


def run_session(root, pob_root, args, logger):
    exe = pob_root / "runtime" / "Path{space}of{space}Building.exe"
    if not exe.is_file():
        raise BridgeError("Custom Path of Building executable not found.")
    with acquire_mailbox_lock(root), ReferenceSession(root, pob_root) as reference:
        process = subprocess.Popen(
            [str(exe)], cwd=str(pob_root), env=reference.environment(),
            stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        logger.info("PoB and quiet mailbox started.")
        previous = None
        failures = 0
        health = HealthReporter(root, pob_root)
        polling = AdaptivePolling(time.monotonic())
        def publish(state, force=False, update_state=None):
            try:
                health.publish(state, failures, force=force, update_state=update_state)
            except Exception as exc:
                # Diagnostics must not stop processing or leak arbitrary errors.
                logger.warning("Health report unavailable: %s", type(exc).__name__)
        try:
            while process.poll() is None:
                try:
                    message = cycle(root, args)
                    failures = 0
                    state = mailbox_state(message)
                    if message != previous:
                        logger.info("%s", message)
                        previous = message
                except BridgeError as exc:
                    failures += 1
                    state = error_state(exc)
                    delay = polling.delay(state, failures, time.monotonic())
                    logger.warning("Mailbox retry in %ss: %s", delay, exc)
                    previous = None
                except Exception as exc:
                    failures += 1
                    state = "internal_error"
                    delay = polling.delay(state, failures, time.monotonic())
                    logger.warning("Mailbox retry in %ss: %s", delay, type(exc).__name__)
                    previous = None
                if process.poll() is None:
                    publish(state)
                if not failures:
                    delay = polling.delay(state, failures, time.monotonic())
                wait_for_cycle(process, root, state, failures, delay)
        finally:
            reference.close()  # Finish any bounded local job before source updates.
            logger.info("Quiet mailbox session ended.")
            # Apply source updates only after a normal exit, under the mailbox lock.
            # The next launch imports the new modules; no in-place hot reload.
            if process.poll() is not None:
                update_state = "abnormal_exit"
                if process.returncode == 0:
                    try:
                        update_state = update_after_close(root, pob_root)
                    except Exception as exc:
                        update_state = "internal_error"
                        logger.warning("Updater error: %s", type(exc).__name__)
                logger.info("Automatic update: %s", update_state)
                publish("stopped", force=True, update_state=update_state)
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--league", required=True)
    parser.add_argument("--level", required=True, type=int, choices=range(1, 101))
    parser.add_argument("--max-chaos", required=True, type=int, choices=range(1, 10001))
    args = parser.parse_args()
    logger = logging.getLogger("pob-ai-quiet")
    logger.setLevel(logging.INFO)
    logger.propagate = False
    try:
        local = os.environ.get("LOCALAPPDATA")
        if not local:
            raise BridgeError("LOCALAPPDATA unavailable.")
        root = Path(local) / "PoBTradeBridge"
        root.mkdir(parents=True, exist_ok=True)
        handler = RotatingFileHandler(
            root / "mailbox.log", maxBytes=262144, backupCount=2, encoding="utf-8"
        )
        handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(message)s"))
        logger.addHandler(handler)
        return run_session(root, Path(__file__).resolve().parent.parent, args, logger)
    except Exception as exc:
        message = str(exc) if isinstance(exc, BridgeError) else "Launcher failed: " + type(exc).__name__
        if logger.handlers:
            logger.error("%s", message)
        if os.name == "nt":
            ctypes.windll.user32.MessageBoxW(None, message, "PoB AI Quiet Launcher", 0x10)
        return 1
    finally:
        for handler in list(logger.handlers):
            handler.close()
            logger.removeHandler(handler)


if __name__ == "__main__":
    raise SystemExit(main())
