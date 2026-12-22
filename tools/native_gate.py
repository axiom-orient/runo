"""Pure acceptance rules for the macOS checks."""
import re

from apple_package_runner import swift_testing_counts

# These exercise callback ownership without requiring a running content process.
INTERRUPTIONS = """
preCancelledNavigationDoesNotSubmitWork
lateNavigationInterruptDoesNotStopTheNextLoad
admittedScriptInterruptionIsReportedExactlyOnce
cancelledJavaScriptCallbackCannotCompleteTheNextEvaluation
preCancelledSnapshotDoesNotSubmitWork
cancelledSnapshotCallbackCannotCompleteTheNextCapture
scriptCancellationIgnoresLateAndDuplicateCallbacks
timeoutReleasesUnansweredScriptWait
""".split()

WEB = """
runsStandaloneJavaScriptWithoutParsingSourceAsHTML
runsLocalPureHTMLWithInjectedJSON
unresolvedSkillPromiseTimesOut
networkAPIsAreBlockedInsideThePage
rejectsInvalidJSONResponseWithoutEchoingPayload
interactiveHTMLPackPresentsEvaluatesAndExportsGeneratedContent
browserEnforcesHTMLJavaScriptAndObservationBounds
browserObservesAndActsThroughTypedPrivacyFilteredContract
browserRequiresReplacementAfterInterruptedJavaScript
browserRequiresReplacementAfterContentProcessTerminationDuringJavaScript
constrainedBrowserPolicyCompilesForRootQueryOrigins
browserToolPackExposesTypedActionsWithoutArbitraryJavaScript
agentExecutesApprovedBrowserActionAndReturnsObservationToModel
""".split()
CALLBACK = """
callbackAndRebind callbackPendingResultIsDeliveredAtomically repeatedLifecycle
cancellationDuringStartAndWait timeoutCleanup addressInUseFallback bothPortsOccupied
connectionAdmissionLimitFailsClosed cancellationDrainsAcceptedConnection
timeoutDrainsAcceptedConnections successfulCallbackDrainsOtherConnections
malformedHeaderDoesNotHang cancellationRejectsCachedCallback
""".split()


def assess_suite(result, log, cases, source=None):
    titles = {method: title for title, method in re.findall(
        r'@Test\(("[^"]+")\)\s+func (\w+)\(', source or "")}
    if source is None:
        titles = {method: method + "()" for method in cases}
    undefined = sorted(set(cases) - titles.keys())
    expected = {titles[method] for method in cases if method in titles}
    count, skipped = swift_testing_counts(log)
    passed = re.findall(r"^✔ Test (?!run with )(.+?) passed after ", log, re.M)
    failed = re.findall(r"^✘ Test (?!run with )(.+?) failed after ", log, re.M)
    return dict(result, undefined=undefined, passed=passed, failed=failed, skipped=skipped,
                  missing=sorted(expected - set(passed + failed)),
                  ok=bool(cases) and not undefined and len(expected) == len(cases)
                  and result["exit"] == 0 and not skipped and not failed
                  and set(passed) == expected and count == len(passed) == len(cases))


def verdict(control, suite, unchanged):
    if not unchanged:
        return "SOURCE_CHANGED"
    if control is not None:
        if not control.get("launched", True):
            return "SUITE_FAILED"
        if not control["ok"]:
            return "BLOCKED_HOST"
    return "PASS" if suite["ok"] else "SUITE_FAILED"
