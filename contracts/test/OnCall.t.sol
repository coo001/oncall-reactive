// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Test, Vm} from "forge-std/Test.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {IReactive} from "reactive-lib/interfaces/IReactive.sol";
import {DemoOrigin} from "../src/DemoOrigin.sol";
import {DemoDest} from "../src/DemoDest.sol";
import {CaseBoard} from "../src/CaseBoard.sol";
import {PatientRC} from "../src/PatientRC.sol";
import {WatchdogRC} from "../src/WatchdogRC.sol";
import {OnCallTypes as T} from "../src/OnCallTypes.sol";
import {MockSystem} from "./MockSystem.sol";

/// Local loop: every contract lives on one EVM. The harness plays the Reactive relay:
/// it forwards emitted logs to matching subscribers (skipping contracts in debt, like the real network)
/// and delivers queued callbacks through a fake callback proxy, overwriting the first argument.
contract OnCallTest is Test {
    address constant SYS = 0x8888888888888888888888888888888888888888;
    address constant PROXY = address(0xCA11BAC0);
    // Protocol values from dev.reactive.network/subscriptions ("Subscribing To CRON Events").
    address constant CRON = 0x0000000000000000000000000000000000fffFfF;
    uint256 constant CRON_TOPIC = 0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70; // Cron100
    uint256 constant ORIGIN_CHAIN = 11155111; // Ethereum Sepolia
    uint256 constant PING_TOPIC = uint256(keccak256("Ping(uint256,address,uint256)"));

    MockSystem sys;
    DemoOrigin origin;
    DemoDest dest;
    CaseBoard board;
    PatientRC patient;
    WatchdogRC dog;
    uint256 diagKey = 0xD1A6;
    address diag;

    uint64 constant STALL = 60;
    uint64 constant RX_WAIT = 300;
    uint64 constant COOLDOWN = 600;
    uint256 constant CASE_CAP = 0.5 ether;
    uint256 constant DAY_CAP = 0.8 ether;
    uint256 constant SELF_RESERVE = 1 ether;

    function setUp() public {
        vm.warp(1_800_000_000);
        vm.chainId(ORIGIN_CHAIN);
        vm.etch(SYS, address(new MockSystem()).code);
        sys = MockSystem(payable(SYS));
        diag = vm.addr(diagKey);
        origin = new DemoOrigin();
        dest = new DemoDest(IPayable(payable(PROXY)));
        board = new CaseBoard(IPayable(payable(PROXY)), diag);
        _deploy(PING_TOPIC);
        vm.recordLogs();
    }

    function _deploy(uint256 patientTopic) internal {
        patient = new PatientRC(block.chainid, address(origin), address(dest), patientTopic);
        dog = new WatchdogRC{value: 3 ether}(
            WatchdogRC.Config({
                originChainId: block.chainid,
                origin: address(origin),
                dest: address(dest),
                board: address(board),
                patient: address(patient),
                diagnoser: diag,
                cronContract: CRON,
                cronTopic0: CRON_TOPIC,
                stallTimeout: STALL,
                rxTimeout: RX_WAIT,
                cooldown: COOLDOWN,
                perCaseCap: CASE_CAP,
                dailyCap: DAY_CAP,
                minSelfReserve: SELF_RESERVE
            })
        );
        board.setWatchdog(address(dog));
    }

    // ---------------- relay harness ----------------

    function _deliver(address emitter, bytes32[] memory topics, bytes memory data) internal {
        uint256 n = sys.subCount();
        for (uint256 i; i < n; ++i) {
            (address subscriber, address subEmitter, uint256 topic0, bool active) = sys.subs(i);
            if (!active || subEmitter != emitter || topic0 != uint256(topics[0])) continue;
            if (sys.debt(subscriber) > 0) continue; // an indebted contract goes quiet
            IReactive.LogRecord memory rec;
            rec.chainId = block.chainid;
            rec.contractAddress = emitter;
            rec.topic0 = uint256(topics[0]);
            if (topics.length > 1) rec.topic1 = uint256(topics[1]);
            if (topics.length > 2) rec.topic2 = uint256(topics[2]);
            if (topics.length > 3) rec.topic3 = uint256(topics[3]);
            rec.data = data;
            vm.prank(SYS);
            IReactive(payable(subscriber)).react(rec);
        }
    }

    function _pump() internal {
        for (uint256 round; round < 12; ++round) {
            Vm.Log[] memory logs = vm.getRecordedLogs();
            bool moved;
            for (uint256 i; i < logs.length; ++i) {
                address e = logs[i].emitter;
                if (e == address(origin) || e == address(dest) || e == address(board)) {
                    _deliver(e, logs[i].topics, logs[i].data);
                    moved = true;
                }
            }
            while (sys.pending() > 0) {
                MockSystem.Cb memory cb = sys.pop();
                bytes memory p = cb.payload;
                address from = cb.from;
                assembly {
                    mstore(add(p, 36), from)
                }
                vm.prank(PROXY);
                (bool ok,) = cb.recipient.call(p);
                assertTrue(ok, "callback reverted");
                moved = true;
            }
            if (!moved) return;
        }
        revert("relay did not settle");
    }

    function _cron() internal {
        bytes32[] memory topics = new bytes32[](1);
        topics[0] = bytes32(CRON_TOPIC);
        _deliver(CRON, topics, "");
        _pump();
    }

    function _ping() internal {
        origin.ping();
        _pump();
    }

    function _rx(uint256 id, bytes32 code, uint8 action, uint256 amount) internal view returns (T.Rx memory rx) {
        rx = T.Rx({
            caseId: id,
            patient: address(patient),
            code: code,
            action: action,
            amount: amount,
            evidenceHash: keccak256("evidence"),
            deadline: uint64(block.timestamp + 600)
        });
    }

    function _sign(uint256 key, T.Rx memory rx) internal view returns (bytes memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, T.digest(block.chainid, address(board), rx));
        return abi.encodePacked(r, s, v);
    }

    function _submit(uint256 key, T.Rx memory rx) internal returns (bool ok) {
        ok = board.submitRx(rx, _sign(key, rx));
        _pump();
    }

    function _status(uint256 id) internal view returns (uint8 status, uint256 spent, bytes32 reason) {
        (, status,,,,,,,, spent,, reason) = board.cases(id);
    }

    function _stallAndOpen() internal {
        sys.setDebt(address(patient), 0.2 ether);
        _ping();
        _ping();
        assertEq(dest.pongs(), 0);
        vm.warp(block.timestamp + STALL + 1);
        _cron();
        (uint8 st,,) = _status(1);
        assertEq(st, T.ST_OPEN);
    }

    // ---------------- tests ----------------

    function test_HealthyLoop_NoCase() public {
        _ping();
        _ping();
        assertEq(dest.pongs(), 2);
        assertEq(dog.unanswered(), 0);
        vm.warp(block.timestamp + 10 * STALL);
        _cron();
        assertEq(board.caseCount(), 0);
    }

    function test_NoCaseBeforeTimeout() public {
        sys.setDebt(address(patient), 1);
        _ping();
        vm.warp(block.timestamp + STALL - 1);
        _cron();
        assertEq(board.caseCount(), 0);
    }

    function test_LowReserves_TopUp_Recovers() public {
        _stallAndOpen();
        uint256 before = address(dog).balance;
        assertTrue(_submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether)));
        (uint8 st, uint256 spent, bytes32 reason) = _status(1);
        assertEq(st, T.ST_TREATED);
        assertEq(spent, 0.3 ether);
        assertEq(reason, T.OK_TOPPED_UP);
        assertEq(before - address(dog).balance, 0.3 ether);
        assertEq(sys.debt(address(patient)), 0);
        assertEq(sys.reserve(address(patient)), 0.1 ether);

        vm.warp(block.timestamp + 7);
        _ping(); // the patient answers again
        assertEq(dest.pongs(), 1);
        (st,,) = _status(1);
        assertEq(st, T.ST_RECOVERED);
        (,,,, uint64 recovery,,,,,,,) = board.cases(1);
        assertEq(recovery, 7);
        assertEq(dog.caseStatus(), T.ST_NONE);
        assertEq(dog.unanswered(), 0); // the two missed pings are written off

        vm.warp(block.timestamp + 10 * STALL);
        _cron();
        assertEq(board.caseCount(), 1);
    }

    function test_TopicMismatch_PageHuman_SpendsNothing() public {
        // Fresh pair where the patient subscribed to a wrong topic hash. Reserve is fine, it just never reacts.
        origin = new DemoOrigin();
        dest = new DemoDest(IPayable(payable(PROXY)));
        board = new CaseBoard(IPayable(payable(PROXY)), diag);
        _deploy(uint256(keccak256("Ping(uint256)")));
        _ping();
        assertEq(patient.reactions(), 0);
        vm.warp(block.timestamp + STALL + 1);
        _cron();
        uint256 before = address(dog).balance;
        assertTrue(_submit(diagKey, _rx(1, "TOPIC0_MISMATCH", T.RX_PAGE_HUMAN, 0)));
        (uint8 st, uint256 spent, bytes32 reason) = _status(1);
        assertEq(st, T.ST_HUMAN_NEEDED);
        assertEq(spent, 0);
        assertEq(reason, T.OK_PAGED);
        assertEq(address(dog).balance, before);
        // a later top-up for the same case is refused: the case is no longer undecided
        assertFalse(_submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.1 ether)));
        assertEq(address(dog).balance, before);
    }

    function test_Reject_UnknownSigner_OnBoard() public {
        _stallAndOpen();
        uint256 before = address(dog).balance;
        assertFalse(_submit(0xBAD, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether)));
        (uint8 st,,) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(address(dog).balance, before);
    }

    function test_Reject_UnknownSigner_OnWatchdog() public {
        // Even if a forged Prescription log reached the watchdog, it re-checks the signature itself.
        _stallAndOpen();
        T.Rx memory rx = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether);
        bytes32[] memory topics = new bytes32[](3);
        topics[0] = keccak256("Prescription(uint256,address,bytes32,uint8,uint256,bytes32,uint64,bytes)");
        topics[1] = bytes32(uint256(1));
        topics[2] = bytes32(uint256(uint160(address(patient))));
        uint256 before = address(dog).balance;
        _deliver(
            address(board),
            topics,
            abi.encode(rx.code, rx.action, rx.amount, rx.evidenceHash, rx.deadline, _sign(0xBAD, rx))
        );
        _pump();
        (uint8 st,, bytes32 reason) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(reason, T.NO_BAD_SIGNER);
        assertEq(address(dog).balance, before);
    }

    function test_Reject_OverCaseCap_ThenValidRxWorks() public {
        _stallAndOpen();
        uint256 before = address(dog).balance;
        assertTrue(_submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, CASE_CAP + 1)));
        (uint8 st, uint256 spent, bytes32 reason) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(spent, 0);
        assertEq(reason, T.NO_CASE_CAP);
        assertEq(address(dog).balance, before);
        assertTrue(_submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether)));
        (st,,) = _status(1);
        assertEq(st, T.ST_TREATED);
    }

    function test_Reject_ReservedActionAndPageWithAmount() public {
        _stallAndOpen();
        _submit(diagKey, _rx(1, "DEST_IN_DEBT", T.RX_PAY_DEST, 0.1 ether));
        (,, bytes32 reason) = _status(1);
        assertEq(reason, T.NO_ACTION);
        _submit(diagKey, _rx(1, "TOPIC0_MISMATCH", T.RX_PAGE_HUMAN, 1));
        (,, reason) = _status(1);
        assertEq(reason, T.NO_NONZERO_PAGE);
    }

    function test_Reject_Replay() public {
        _stallAndOpen();
        T.Rx memory rx = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether);
        bytes memory sig = _sign(diagKey, rx);
        assertTrue(board.submitRx(rx, sig));
        assertFalse(board.submitRx(rx, sig)); // same signature, before the first one even lands
        _pump();
        assertFalse(board.submitRx(rx, sig));
        (, uint256 spent,) = _status(1);
        assertEq(spent, 0.3 ether);
        assertEq(dog.spentToday(), 0.3 ether);
    }

    function test_Reject_TwoPrescriptionsSameCase_PaysOnce() public {
        _stallAndOpen();
        T.Rx memory a = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether);
        T.Rx memory b = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.2 ether);
        assertTrue(board.submitRx(a, _sign(diagKey, a)));
        assertTrue(board.submitRx(b, _sign(diagKey, b))); // both accepted by the board before any verdict
        _pump();
        (uint8 st, uint256 spent, bytes32 reason) = _status(1);
        assertEq(st, T.ST_TREATED);
        assertEq(spent, 0.3 ether);
        assertEq(reason, T.NO_STALE_CASE);
    }

    function test_Reject_Expired() public {
        _stallAndOpen();
        T.Rx memory rx = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether);
        vm.warp(uint256(rx.deadline) + 1);
        assertFalse(_submit(diagKey, rx));
    }

    function test_Reject_SelfReserve() public {
        _stallAndOpen();
        vm.deal(address(dog), SELF_RESERVE + 0.1 ether);
        _submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether));
        (uint8 st,, bytes32 reason) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(reason, T.NO_RESERVE);
    }

    function test_DepositFailure_IsRecorded_NotReverted() public {
        _stallAndOpen();
        sys.setDepositBroken(true);
        uint256 before = address(dog).balance;
        _submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether));
        (uint8 st,, bytes32 reason) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(reason, T.NO_DEPOSIT_FAILED);
        assertEq(address(dog).balance, before);
    }

    function test_Escalate_NoDiagnosis() public {
        _stallAndOpen();
        vm.warp(block.timestamp + RX_WAIT);
        _cron();
        (uint8 st,, bytes32 reason) = _status(1);
        assertEq(st, T.ST_HUMAN_NEEDED);
        assertEq(reason, T.ESC_NO_DIAGNOSIS);
    }

    function test_Escalate_StillDown_NoSecondPayment() public {
        _stallAndOpen();
        _submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.1 ether)); // not enough: debt was 0.2
        assertEq(sys.debt(address(patient)), 0.1 ether);
        _ping();
        vm.warp(block.timestamp + STALL);
        _cron();
        (uint8 st, uint256 spent, bytes32 reason) = _status(1);
        assertEq(st, T.ST_HUMAN_NEEDED);
        assertEq(reason, T.ESC_STILL_DOWN);
        assertEq(spent, 0.1 ether);
        assertFalse(_submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.1 ether)));
        assertEq(dog.spentToday(), 0.1 ether);
    }

    function test_Cooldown_And_DailyCap() public {
        _stallAndOpen();
        _submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.5 ether));
        _ping(); // recovers, case 1 closed
        // second failure right away
        sys.setDebt(address(patient), 0.2 ether);
        _ping();
        vm.warp(block.timestamp + STALL + 1);
        _cron();
        (uint8 st,,) = _status(2);
        assertEq(st, T.ST_OPEN);
        _submit(diagKey, _rx(2, "LOW_RESERVES", T.RX_TOP_UP, 0.2 ether));
        (,, bytes32 reason) = _status(2);
        assertEq(reason, T.NO_COOLDOWN);
        // rxTimeout is shorter than the cooldown, so the case is handed to a human rather than waiting
        vm.warp(block.timestamp + COOLDOWN);
        _cron();
        (st,, reason) = _status(2);
        assertEq(st, T.ST_HUMAN_NEEDED);
    }

    function test_DailyCap() public {
        _stallAndOpen();
        _submit(diagKey, _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.5 ether));
        _ping();
        sys.setDebt(address(patient), 0.2 ether);
        _ping();
        vm.warp(block.timestamp + COOLDOWN + 1); // same UTC day (setUp time is 02:40 UTC)
        _cron();
        _submit(diagKey, _rx(2, "LOW_RESERVES", T.RX_TOP_UP, 0.4 ether));
        (uint8 st,, bytes32 reason) = _status(2);
        assertEq(st, T.ST_OPEN);
        assertEq(reason, T.NO_DAY_CAP);
        _submit(diagKey, _rx(2, "LOW_RESERVES", T.RX_TOP_UP, 0.3 ether));
        (st,,) = _status(2);
        assertEq(st, T.ST_TREATED);
    }

    /// A prescription signed for the same board address on another chain (Base Sepolia) is useless here.
    function test_Reject_SignatureForOtherChain() public {
        _stallAndOpen();
        T.Rx memory rx = _rx(1, "LOW_RESERVES", T.RX_TOP_UP, 0.1 ether);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(diagKey, T.digest(84532, address(board), rx));
        assertFalse(board.submitRx(rx, abi.encodePacked(r, s, v)));
        _pump();
        (uint8 st, uint256 spent,) = _status(1);
        assertEq(st, T.ST_OPEN);
        assertEq(spent, 0);
    }

    function test_Access() public {
        IReactive.LogRecord memory rec;
        vm.expectRevert();
        dog.react(rec);
        vm.expectRevert();
        board.openCase(address(dog), 9, address(patient), 1, 0);
        vm.prank(PROXY);
        vm.expectRevert(abi.encodeWithSelector(CaseBoard.NotWatchdog.selector, address(this)));
        board.openCase(address(this), 9, address(patient), 1, 0);
        vm.expectRevert(CaseBoard.WatchdogAlreadySet.selector);
        board.setWatchdog(address(1));
        vm.prank(address(0xB0B));
        vm.expectRevert(WatchdogRC.NotOwner.selector);
        dog.setCron(false);
    }

    function test_CronSwitch() public {
        dog.setCron(false);
        sys.setDebt(address(patient), 1);
        _ping();
        vm.warp(block.timestamp + 10 * STALL);
        _cron();
        assertEq(board.caseCount(), 0);
        dog.setCron(true);
        _cron();
        assertEq(board.caseCount(), 1);
    }

    function testFuzz_NeverSpendsAboveCaps(uint256 amount, uint8 action) public {
        _stallAndOpen();
        uint256 before = address(dog).balance;
        _submit(diagKey, _rx(1, "LOW_RESERVES", action, amount));
        uint256 spent = before - address(dog).balance;
        assertLe(spent, CASE_CAP);
        assertGe(address(dog).balance, SELF_RESERVE);
        if (action != T.RX_TOP_UP) assertEq(spent, 0);
    }
}
