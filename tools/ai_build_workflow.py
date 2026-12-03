"""Serial, locally opted-in execution of bounded native optimisation tasks.

The quiet mailbox owns the existing session lock. Only a parent summary is
published. Child requests/results and build identity checks stay local.
"""
import base64
import json
import time

from ai_build_orchestration import ENGINES, build_plan, digest
from ai_budget_coordination import coordinate_budget
from ai_trade_mailbox import (BridgeError, ID, MAX_REQUEST, MAX_REPORT, REPO, api,
                              atomic_write, chaos_units, read_local, read_remote,
                              validate_request, validate_report, verify_private)
from ai_trade_transport import (batch_path, load_batch, validate_cancelled,
                                validate_plan, validate_result)

WORKFLOW_SECONDS = 900
ACTIVE_FILE = "workflow-active.json"
CHILD_FILE = "workflow-child.json"
CHILD_PREFIX = "wf-"


class WaitForChild(Exception):
    pass


class StopWorkflow(Exception):
    def __init__(self, reason, diagnostic=None):
        super().__init__(reason)
        self.diagnostic = diagnostic


def child_diagnostic(report, child):
    """Accept fixed numeric native diagnostics only; no arbitrary text."""
    if "workflowDiagnostic" not in report:
        return None
    d = report["workflowDiagnostic"]
    limits = {"phase": (1, 3), "code": (1, 99), "categories": (0, 7),
              "category": (0, 7), "errorLine": (0, 1000000)}
    if (report.get("status") != "error" or type(d) is not dict or set(d) != set(limits)
            or any(type(d[k]) is not int or not lo <= d[k] <= hi
                   for k, (lo, hi) in limits.items())
            or (d["phase"] in (1, 3) and d["code"] > 8)):
        raise BridgeError("Invalid workflow diagnostic.")
    return dict(d, childId=child["id"], childKind=child["kind"])


def validate_workflow(job, league, level, budget):
    fields = {"version", "kind", "id", "league", "expectedLevel", "maxChaos", "inputs", "prices"}
    if (type(job) is not dict or set(job) != fields or type(job["version"]) is not int
            or job["version"] != 1 or job["kind"] != "workflow"
            or not isinstance(job["id"], str) or not ID.fullmatch(job["id"])
            or job["id"].startswith(CHILD_PREFIX) or job["league"] != league
            or type(job["expectedLevel"]) is not int or not 1 <= job["expectedLevel"] <= level <= 100
            or type(job["maxChaos"]) is not int or not 1 <= job["maxChaos"] <= min(budget, 10000)
            or type(job["inputs"]) is not dict or set(job["inputs"]) - set(ENGINES)
            or type(job["prices"]) is not dict or set(job["prices"]) - (set(job["inputs"]) - {"equipment"})):
        raise BridgeError("Invalid workflow scope.")
    for domain, supplied in job["inputs"].items():
        kind, fields = ENGINES[domain]
        if type(supplied) is not dict or set(supplied) != fields:
            raise BridgeError("Invalid workflow candidate fields.")
        child = dict(version=1, kind=kind, id="workflow-validation", league=league,
                     expectedLevel=job["expectedLevel"], **supplied)
        if kind == "trade_search":
            child.update(realm="pc", source="manual", currency="chaos",
                         maxLevel=job["expectedLevel"], minResistance={})
            validate_plan(child, league, level, job["maxChaos"])
        else:
            if kind == "passive":
                child["expectedPointsUsed"] = 0  # actual count comes from fresh assessment
            validate_request(child, league, level, job["maxChaos"])
            prices = job["prices"].get(domain, {})
            if type(prices) is not dict or set(prices) - {row["id"] for row in child["candidates"]}:
                raise BridgeError("Invalid workflow price identities.")
            for price in prices.values():
                if price is not None:
                    chaos_units(price)
    try:
        if len(json.dumps(job, indent=2, allow_nan=False).encode("utf-8")) > MAX_REQUEST:
            raise BridgeError("Workflow request too large.")
    except (TypeError, ValueError, UnicodeError):
        raise BridgeError("Invalid workflow JSON.") from None
    return job


def child_id(parent, label):
    return CHILD_PREFIX + digest({"parent": parent, "step": label})[:48]


def assessment_job(parent, label):
    return dict(version=1, kind="assessment", id=child_id(parent, label),
                league=parent["league"], expectedLevel=parent["expectedLevel"])


def result_path(root, rid):
    return root / ("result-" + rid + ".json")


def current_request(root):
    path = root / "request.json"
    if not path.exists():
        return None
    job = read_local(path, MAX_REQUEST)
    if type(job) is not dict or not isinstance(job.get("id"), str) or not ID.fullmatch(job["id"]):
        raise BridgeError("Existing local request is invalid; inspect it manually.")
    return job


def active_record(root):
    path = root / ACTIVE_FILE
    if not path.exists():
        return None
    row = read_local(path, 2 * MAX_REQUEST)  # nested pretty-printed request
    if (type(row) is not dict or set(row) != {"version", "job", "startedAt"}
            or type(row["version"]) is not int or row["version"] != 1
            or type(row["startedAt"]) is not int or row["startedAt"] <= 0
            or type(row["job"]) is not dict or not isinstance(row["job"].get("id"), str)
            or not ID.fullmatch(row["job"]["id"]) or row["job"].get("kind") != "workflow"):
        raise BridgeError("Invalid active workflow record.")
    return row


def protect_active(root, remote, branch):
    """A different remote job cannot interrupt an unreturned parent."""
    active = active_record(root)
    if active is None:
        return
    parent = active["job"]
    if remote == parent:
        return
    done = read_remote("results/result-" + parent["id"] + ".json", branch, MAX_REPORT)
    if (type(done) is not dict or done.get("id") != parent["id"]
            or done.get("kind") != "workflow" or done.get("status") not in ("ok", "error")):
        raise BridgeError("An active workflow must finish before replacing its request.")
    (root / ACTIVE_FILE).unlink()
    (root / CHILD_FILE).unlink(missing_ok=True)


def run_child(root, parent, child, started, now, *, initial=False):
    path = result_path(root, child["id"])
    current = current_request(root)
    if path.exists():
        report = read_local(path, MAX_REPORT)
        if type(report) is not dict:
            raise BridgeError("Invalid workflow child report.")
        diagnostic = child_diagnostic(report, child)
        report = {k: v for k, v in report.items() if k != "workflowDiagnostic"}
        if child["kind"] == "trade_search":
            if batch_path(root, child).exists():
                validate_result(report, child, load_batch(root, child))
            else:
                validate_cancelled(report, child)
        else:
            validate_report(report, child)
        if not started <= report["generatedAt"] <= now:
            raise StopWorkflow("child_timestamp_mismatch")
        if report["status"] != "ok":
            raise StopWorkflow("child_failed", diagnostic)
        if report["generatedAt"] >= started + WORKFLOW_SECONDS:
            raise StopWorkflow("workflow_expired")
        return report
    if current == child:
        if child["kind"] == "trade_search" and not batch_path(root, child).exists():
            raise WaitForChild("Manual trade plan awaiting local approval and evidence.")
        raise WaitForChild("Offline analysis ready. PoB will process it automatically.")
    if current is not None and not result_path(root, current["id"]).exists():
        raise WaitForChild("A different local request is still outstanding; complete it first.")
    if not started <= now < started + WORKFLOW_SECONDS:
        raise StopWorkflow("workflow_expired")
    if current is not None and current["id"] == child["id"]:
        raise BridgeError("Workflow child request changed.")
    if child["kind"] == "trade_search" and batch_path(root, child).exists():
        raise BridgeError("Workflow child approval evidence already exists.")
    # Sidecar is local-only. Native PoB rejects reserved child IDs unless
    # the sidecar matches and its in-memory saved-state guard still holds.
    atomic_write(root / CHILD_FILE, dict(version=1, parentId=parent["id"],
                 childId=child["id"], initial=int(initial), expiresAt=started + WORKFLOW_SECONDS))
    atomic_write(root / "request.json", child)
    raise WaitForChild("New offline analysis staged. No click required.")


def execute(root, parent, started, now, approved_level):
    """Deterministic replay from immutable child results; no repeated staging.
    Existing validators and the native context guard are both mandatory.
    """
    assessment = run_child(root, parent, assessment_job(parent, "initial"), started, now, initial=True)
    plan = build_plan(assessment, parent["league"], approved_level, parent["maxChaos"], parent["inputs"])
    if plan["referenceBlocked"]:
        raise StopWorkflow("reference_blocked")
    evaluations, tasks = [], []
    for task in plan["tasks"]:
        child = task["request"]
        public = {"domain": task["domain"], "engine": task["engine"], "state": task["state"]}
        if child is not None:
            child = dict(child, id=child_id(parent, task["domain"]))
            report = run_child(root, parent, child, started, now)
            # Reassess after every child, even the last. Native guard also
            # compares saved state in memory before and after each child.
            check = run_child(root, parent, assessment_job(parent, "verify-" + task["domain"]),
                              started, now)
            if check["generatedAt"] < report["generatedAt"] or check["baseline"] != assessment["baseline"]:
                raise StopWorkflow("reference_changed")
            evaluations.append({"request": child, "report": report,
                                "prices": parent["prices"].get(task["domain"], {})})
            public.update(state="evaluated", requestId=child["id"], verificationId=check["id"])
        tasks.append(public)
    budget = coordinate_budget(assessment, parent["league"], approved_level, parent["maxChaos"],
                               evaluations, root=root)
    return {"assessmentId": assessment["id"], "referenceDigest": plan["referenceDigest"],
            "expectedLevel": parent["expectedLevel"], "maxChaos": parent["maxChaos"],
            "tasks": tasks, "budget": budget, "evaluatedCount": len(evaluations),
            "inputRequiredCount": sum(t["state"] == "input_required" for t in tasks),
            "marketConfirmed": 0, "recommendationEligible": 0, "allocatedChaos": 0}


# Display-only sidecar. Never read by the executor or used as authority.
# Keep the last observation across restart, with no child inputs or raw errors.
def publish_workflow_ui(root, parent, phase, *, report=None, waiting=None):
    try:
        view = dict(version=1, id=parent["id"], phase=phase,
                    observedAt=int(time.time()), expectedLevel=parent["expectedLevel"],
                    maxChaos=parent["maxChaos"])
        if phase == "waiting":
            view["waiting"] = {
                "Manual trade plan awaiting local approval and evidence.": "manual_approval",
                "Offline analysis ready. PoB will process it automatically.": "native_pending",
                "A different local request is still outstanding; complete it first.": "other_pending",
                "New offline analysis staged. No click required.": "child_staged",
            }.get(waiting, "unknown")
            marker = read_local(root / CHILD_FILE, 1024) if (root / CHILD_FILE).is_file() else None
            child = current_request(root)
            if (type(marker) is dict and marker.get("parentId") == parent["id"]
                    and child is not None and marker.get("childId") == child.get("id")
                    and child.get("kind") in {"assessment", "trade_search", "gem", "passive", "reservation"}):
                view["childKind"] = child["kind"]
        elif phase == "returned":
            view["status"] = report["status"]
            view["generatedAt"] = report["generatedAt"]
            if report["status"] == "ok":
                w = report["workflow"]
                view["tasks"] = [{k: t[k] for k in ("domain", "engine", "state")} for t in w["tasks"]]
                view["evaluatedCount"] = w["evaluatedCount"]
                view["inputRequiredCount"] = w["inputRequiredCount"]
                view["marketConfirmed"] = w["marketConfirmed"]
                view["recommendationEligible"] = w["recommendationEligible"]
                view["allocatedChaos"] = w["allocatedChaos"]
                view["combinedGainKnown"] = w["budget"]["combinedGainKnown"]
                view["dispatchAuthorized"] = w["budget"]["dispatchAuthorized"]
            else:
                view["reason"] = report["reason"]
                if "diagnostic" in report:
                    view["diagnostic"] = {k: report["diagnostic"][k] for k in
                                          ("phase", "code", "categories", "category", "errorLine")}
        else:
            return
        if len(json.dumps(view, indent=2, allow_nan=False).encode("utf-8")) <= 8192:
            atomic_write(root / "workflow-ui-status.json", view)
    except Exception:
        # Display failure must not interrupt, retry or alter execution.
        pass


def workflow_cycle(root, args, branch, parent):
    validate_workflow(parent, args.league, args.level, args.max_chaos)
    path = "results/result-" + parent["id"] + ".json"
    if read_remote(path, branch, MAX_REPORT) is not None:
        active = active_record(root)
        if active is not None and active["job"] == parent:
            (root / ACTIVE_FILE).unlink()
            (root / CHILD_FILE).unlink(missing_ok=True)
        return "Request " + parent["id"] + " already returned."
    if not (root / "auto-analysis.enabled").is_file():
        return "Offline analysis paused. Local opt-in marker is missing."
    now = int(time.time())
    active = active_record(root)
    if active is None:
        current = current_request(root)
        if current is not None and not result_path(root, current["id"]).exists():
            return "A different local request is still outstanding; complete it first."
        if result_path(root, parent["id"]).exists():
            raise BridgeError("Workflow ID already recorded locally.")
        active = dict(version=1, job=parent, startedAt=now)
        atomic_write(root / ACTIVE_FILE, active)
    if active["job"] != parent:
        raise BridgeError("Active workflow identity changed.")
    local = result_path(root, parent["id"])
    # Recompute on retry rather than trusting an injected aggregate result.
    # Preserve the original completion timestamp if an upload failed.
    generated = now
    if local.exists():
        cached = read_local(local, MAX_REPORT)
        generated = cached.get("generatedAt")
        if type(generated) is not int or not active["startedAt"] <= generated <= now:
            raise BridgeError("Invalid cached workflow timestamp.")
    report = dict(version=1, kind="workflow", id=parent["id"], league=parent["league"],
                  generatedAt=generated)
    try:
        report.update(status="ok", workflow=execute(root, parent, active["startedAt"], generated, args.level))
    except WaitForChild as exc:
        if local.exists():
            raise BridgeError("Cached workflow has unfinished child.") from None
        publish_workflow_ui(root, parent, "waiting", waiting=str(exc))
        return str(exc)
    except StopWorkflow as exc:
        report.update(status="error", reason=str(exc))
        if exc.diagnostic is not None:
            report["diagnostic"] = exc.diagnostic
    except BridgeError:
        # No arbitrary exception text or partial recommendation leaves the PC.
        report.update(status="error", reason="invalid_workflow_evidence")
    if local.exists():
        if cached != report:
            raise BridgeError("Cached workflow result changed.")
    else:
        atomic_write(local, report)
    if verify_private() != branch or read_remote("request.json", branch, MAX_REQUEST) != parent:
        raise BridgeError("Workflow mailbox scope changed.")
    encoded = json.dumps(report, indent=2, allow_nan=False).encode("utf-8")
    if len(encoded) > MAX_REPORT:
        raise BridgeError("Workflow report too large.")
    api("repos/" + REPO + "/contents/" + path, "PUT", {
        "message": "Return native workflow " + parent["id"],
        "content": base64.b64encode(encoded).decode("ascii"), "branch": branch})
    publish_workflow_ui(root, parent, "returned", report=report)
    (root / ACTIVE_FILE).unlink()
    (root / CHILD_FILE).unlink(missing_ok=True)
    return "Returned result " + parent["id"] + " to private GitHub mailbox."
