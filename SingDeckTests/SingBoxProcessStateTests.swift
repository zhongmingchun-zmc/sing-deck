import Foundation
import XCTest

final class SingBoxProcessStateTests: XCTestCase {
    private let startedAt = Date(timeIntervalSince1970: 1_700_000_000)

    func testStartAndStopPermissionsForEveryState() {
        let cases: [(SingBoxProcessState, Bool, Bool)] = [
            (.stopped, true, false),
            (.starting, false, true),
            (.running(pid: 42, startedAt: startedAt), false, true),
            (.stopping, false, false),
            (.failed("invalid configuration"), true, false),
            (.unexpectedExit(exitCode: 1, reason: "fatal error"), true, false)
        ]

        for (state, canStart, canStop) in cases {
            XCTAssertEqual(state.canStart, canStart, "Unexpected canStart for \(state)")
            XCTAssertEqual(state.canStop, canStop, "Unexpected canStop for \(state)")
        }
    }

    func testOnlyRunningStateReportsRunningAndProcessIdentifier() {
        let running = SingBoxProcessState.running(pid: 42, startedAt: startedAt)
        XCTAssertTrue(running.isRunning)
        XCTAssertEqual(running.processIdentifier, 42)

        for state in nonRunningStates {
            XCTAssertFalse(state.isRunning, "Unexpected isRunning for \(state)")
            XCTAssertNil(state.processIdentifier, "Unexpected PID for \(state)")
        }
    }

    func testOnlyStartingAndStoppingAreTransitioning() {
        XCTAssertTrue(SingBoxProcessState.starting.isTransitioning)
        XCTAssertTrue(SingBoxProcessState.stopping.isTransitioning)

        let stableStates: [SingBoxProcessState] = [
            .stopped,
            .running(pid: 42, startedAt: startedAt),
            .failed("check failed"),
            .unexpectedExit(exitCode: 9, reason: "")
        ]
        for state in stableStates {
            XCTAssertFalse(state.isTransitioning, "Unexpected transition flag for \(state)")
        }
    }

    func testSuccessfulLifecycleExposesExpectedActionsAtEachStage() {
        // 枚举只描述生命周期状态，不执行迁移或启动进程。
        let lifecycle: [SingBoxProcessState] = [
            .stopped,
            .starting,
            .running(pid: 42, startedAt: startedAt),
            .stopping,
            .stopped
        ]

        XCTAssertEqual(lifecycle.map(\.canStart), [true, false, false, false, true])
        XCTAssertEqual(lifecycle.map(\.canStop), [false, true, true, false, false])
        XCTAssertEqual(lifecycle.map(\.isTransitioning), [false, true, false, true, false])
        XCTAssertEqual(lifecycle.map(\.processIdentifier), [nil, nil, 42, nil, nil])
    }

    func testFailureAndUnexpectedExitPermitRetryWithoutOfferingStop() {
        let failures: [SingBoxProcessState] = [
            .failed("configuration rejected"),
            .unexpectedExit(exitCode: 137, reason: "terminated")
        ]

        for failure in failures {
            XCTAssertTrue(failure.canStart)
            XCTAssertFalse(failure.canStop)
            XCTAssertFalse(failure.isRunning)
            XCTAssertFalse(failure.isTransitioning)
            XCTAssertNil(failure.processIdentifier)
        }
    }

    func testDisplayLabelsForEveryState() {
        let cases: [(SingBoxProcessState, String)] = [
            (.stopped, "已停止"),
            (.starting, "启动中"),
            (.running(pid: 42, startedAt: startedAt), "运行中"),
            (.stopping, "停止中"),
            (.failed("check failed"), "启动失败"),
            (.unexpectedExit(exitCode: 1, reason: "fatal"), "异常退出")
        ]

        for (state, expectedLabel) in cases {
            XCTAssertEqual(state.displayLabel, expectedLabel)
        }
    }

    func testDetailMessagesPreserveProcessAndFailureContext() {
        XCTAssertEqual(SingBoxProcessState.stopped.detailMessage, "内核未运行")
        XCTAssertEqual(SingBoxProcessState.starting.detailMessage, "正在启动 sing-box 内核进程…")
        XCTAssertEqual(SingBoxProcessState.stopping.detailMessage, "正在停止 sing-box 内核进程…")
        XCTAssertEqual(
            SingBoxProcessState.running(pid: 42, startedAt: startedAt).detailMessage,
            "进程运行正常（PID: 42）"
        )
        XCTAssertEqual(SingBoxProcessState.failed("invalid rule").detailMessage, "invalid rule")
        XCTAssertEqual(
            SingBoxProcessState.unexpectedExit(exitCode: 7, reason: "").detailMessage,
            "进程异常退出（退出码: 7）"
        )
        XCTAssertEqual(
            SingBoxProcessState.unexpectedExit(exitCode: 7, reason: "fatal error").detailMessage,
            "进程异常退出（退出码: 7）：fatal error"
        )
    }

    func testEqualityIncludesAssociatedValues() {
        let running = SingBoxProcessState.running(pid: 42, startedAt: startedAt)
        XCTAssertEqual(running, .running(pid: 42, startedAt: startedAt))
        XCTAssertNotEqual(running, .running(pid: 43, startedAt: startedAt))
        XCTAssertNotEqual(running, .running(pid: 42, startedAt: startedAt.addingTimeInterval(1)))
        XCTAssertEqual(SingBoxProcessState.failed("error"), .failed("error"))
        XCTAssertNotEqual(SingBoxProcessState.failed("error"), .failed("other error"))
        XCTAssertNotEqual(
            SingBoxProcessState.unexpectedExit(exitCode: 1, reason: "fatal"),
            .unexpectedExit(exitCode: 2, reason: "fatal")
        )
        XCTAssertNotEqual(
            SingBoxProcessState.unexpectedExit(exitCode: 1, reason: "fatal"),
            .unexpectedExit(exitCode: 1, reason: "other reason")
        )
        XCTAssertNotEqual(SingBoxProcessState.stopped, .stopping)
    }

    private var nonRunningStates: [SingBoxProcessState] {
        [
            .stopped,
            .starting,
            .stopping,
            .failed("check failed"),
            .unexpectedExit(exitCode: 1, reason: "fatal")
        ]
    }
}
