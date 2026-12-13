"""Summarize only test outcomes from the Flutter machine stream."""
import argparse
import json
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("events", type=Path)
parser.add_argument("report", type=Path)
mode = parser.add_mutually_exclusive_group()
mode.add_argument("--strict-stage2", action="store_true")
mode.add_argument("--strict-auth", action="store_true")
mode.add_argument("--strict-connected", action="store_true")
args = parser.parse_args()

tests = {}
suites = {}
outcomes = []
errors = {}
recovery = []
done = []
for line in args.events.read_text(encoding="utf-8-sig").splitlines():
    try:
        event = json.loads(line)
    except json.JSONDecodeError:
        continue
    if not isinstance(event, dict):
        continue
    kind = event.get("type")
    if kind == "suite":
        suites[event["suite"]["id"]] = event["suite"].get("path") or ""
    elif kind == "testStart":
        tests[event["test"]["id"]] = event["test"]
    elif kind == "testDone" and not event.get("hidden"):
        outcomes.append(event)
    elif kind == "print" and event.get("message", "").startswith("Stage 2B recovery call="):
        recovery.append(event["message"])
    elif kind == "error":
        errors[event.get("testID")] = (event.get("error", ""), event.get("stackTrace", ""))
    elif kind == "done":
        done.append(event.get("success") is True)

passed = 0
failed = 0
failed_tests = []
skipped = []
allowed_skips = []
for event in outcomes:
    test = tests[event["testID"]]
    name = test["name"]
    suite = Path(suites.get(test["suiteID"], "")).name
    if event.get("skipped"):
        skipped.append(name)
        if suite in {"stage2b_live_test.dart", "atlas_auth_live_test.dart"}:
            allowed_skips.append(name)
    elif event["result"] == "success":
        passed += 1
    else:
        failed += 1
        detail = {"suite": suite, "test": name}
        if suite == "update_windows_transaction_test.dart":
            # This fixture only uses a disposable dummy executable and paths.
            message, stack = errors.get(event["testID"], ("", ""))
            detail["error"] = message[:2000]
            detail["stack"] = stack[:1500]
        failed_tests.append(detail)

report = dict(passed=passed, failed=failed, failed_tests=failed_tests, skipped=skipped, recovery=recovery)
args.report.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
print(json.dumps(report))
if done != [True] or failed:
    raise SystemExit("Flutter machine stream did not show a complete successful suite")
if args.strict_stage2:
    if passed != 7 or skipped or len(recovery) != 2:
        raise SystemExit("Strict Stage 2B requires seven passes and two recovery measurements")
elif args.strict_auth:
    if passed != 1 or skipped or not any(
        test["name"].startswith("AUTH-01 register, verify and reset")
        for test in tests.values()
    ):
        raise SystemExit("Strict AUTH-01 requires the connected account scenario to pass")
elif args.strict_connected:
    if passed < 796 or skipped or len(recovery) != 2 or not any(
        test["name"].startswith("AUTH-01 register, verify and reset")
        for test in tests.values()
    ):
        raise SystemExit("Connected verification requires AUTH-01, two recovery measurements and at least 796 passes without skips")
elif passed < 788 or len(skipped) != 8 or skipped != allowed_skips:
    raise SystemExit("Unexpected Flutter test count or skipped tests")
