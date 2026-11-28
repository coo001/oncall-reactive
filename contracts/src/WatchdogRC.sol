// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "reactive-lib/base/AbstractReactive.sol";
import {ISystemContract} from "reactive-lib/interfaces/ISystemContract.sol";
import {OnCallTypes as T} from "./OnCallTypes.sol";

interface IDepositTo {
    /// Pays the debt of `target` and credits the rest to its reserve (dev.reactive.network/economy,
    /// "Deposit to Reserves via the System Contract").
    function depositTo(address target) external payable;
}

/// Watches one patient, opens an incident when answers stop, and enforces the model's signed prescription
/// inside hard limits. The model key can only propose; this contract holds the funds and decides.
contract WatchdogRC is AbstractReactive {
    struct Config {
        uint256 originChainId; // Ethereum Sepolia 11155111 in the deployed demo (any supported origin works)
        address origin; // emits Ping
        address dest; // emits Pong
        address board; // CaseBoard on the origin chain
        address patient; // reactive contract being watched
        address diagnoser; // key the agent signs with
        address cronContract; // legacy system contract 0x…fffFfF, emitter of the Cron events
        uint256 cronTopic0; // Cron100 in the demo: one billed tick per ~100 s
        uint64 stallTimeout; // seconds without progress before a case opens / a treatment is judged failed
        uint64 rxTimeout; // seconds to wait for a diagnosis before paging a human
        uint64 cooldown; // seconds between paid treatments
        uint256 perCaseCap;
        uint256 dailyCap;
        uint256 minSelfReserve; // never spend below this, the watchdog must stay alive itself
    }

    uint256 internal constant PING_TOPIC0 = uint256(keccak256("Ping(uint256,address,uint256)"));
    uint256 internal constant PONG_TOPIC0 = uint256(keccak256("Pong(uint256,address,uint256)"));
    uint256 internal constant RX_TOPIC0 =
        uint256(keccak256("Prescription(uint256,address,bytes32,uint8,uint256,bytes32,uint64,bytes)"));
    /// Sized from a fork rehearsal on Ethereum Sepolia (2026-11-28): openCase used about 460k gas there (state
    /// writes are expensive on Sepolia now), and the callback proxy keeps `_extraGas` + `_maxChargeGas`
    /// (150k + 50k) out of the limit before it calls the board. The fee follows gas used, not this limit.
    uint64 internal constant CALLBACK_GAS = 1_000_000;

    event Watching(address indexed patient, bool cronOn);
    event Verdict(uint256 indexed caseId, uint8 status, bytes32 reason, uint256 spent);

    error NotOwner();

    address public immutable OWNER;
    Config public cfg;

    uint256 public pings;
    uint256 public pongs;
    uint256 public forgiven; // pings written off when a case closes (missed events are not replayed)
    uint64 public stallClock; // last moment of progress

    uint256 public caseId; // last opened case
    uint8 public caseStatus; // T.ST_* of the active case, ST_NONE when idle
    uint64 public openedAt;
    uint64 public treatedAt;

    uint64 public lastPaidAt;
    uint256 public spentDay; // day index (unix / 1 days)
    uint256 public spentToday;
    bool public cronOn;

    constructor(Config memory c) payable {
        OWNER = msg.sender;
        cfg = c;
        SYSTEM.subscribe(c.originChainId, c.origin, PING_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(c.originChainId, c.dest, PONG_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        SYSTEM.subscribe(c.originChainId, c.board, RX_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
        _cron(true);
        emit Watching(c.patient, true);
    }

    /// Cron ticks are billed per tick; the owner can stop watching without redeploying.
    function setCron(bool on) external {
        if (msg.sender != OWNER) revert NotOwner();
        if (on != cronOn) _cron(on);
        emit Watching(cfg.patient, on);
    }

    function unanswered() public view returns (uint256) {
        uint256 done = pongs + forgiven;
        return pings > done ? pings - done : 0;
    }

    function react(LogRecord calldata log_) external onlySystem {
        Config memory c = cfg;
        if (log_.contractAddress == c.cronContract && log_.topic0 == c.cronTopic0) {
            _tick(c);
        } else if (log_.chainId != c.originChainId) {
            return;
        } else if (log_.contractAddress == c.origin && log_.topic0 == PING_TOPIC0) {
            ++pings;
            if (unanswered() == 1) stallClock = uint64(block.timestamp);
        } else if (log_.contractAddress == c.dest && log_.topic0 == PONG_TOPIC0) {
            ++pongs;
            stallClock = uint64(block.timestamp);
            if (caseStatus != T.ST_NONE) _close(c);
        } else if (log_.contractAddress == c.board && log_.topic0 == RX_TOPIC0) {
            _judge(c, log_);
        }
    }

    // ---- detection ----

    function _tick(Config memory c) internal {
        uint64 nowTs = uint64(block.timestamp);
        if (caseStatus == T.ST_NONE) {
            if (unanswered() > 0 && nowTs - stallClock >= c.stallTimeout) {
                ++caseId;
                caseStatus = T.ST_OPEN;
                openedAt = nowTs;
                _callback(
                    c,
                    abi.encodeWithSignature(
                        "openCase(address,uint256,address,uint256,uint256)", address(0), caseId, c.patient, pings, pongs
                    )
                );
            }
        } else if (caseStatus == T.ST_OPEN) {
            if (nowTs - openedAt >= c.rxTimeout) _verdict(c, caseId, T.ST_HUMAN_NEEDED, T.ESC_NO_DIAGNOSIS, 0);
        } else if (caseStatus == T.ST_TREATED) {
            // Paid once and still silent: do not pay again, hand over to a human.
            if (nowTs - treatedAt >= c.stallTimeout) _verdict(c, caseId, T.ST_HUMAN_NEEDED, T.ESC_STILL_DOWN, 0);
        }
    }

    function _close(Config memory c) internal {
        uint256 id = caseId;
        uint256 took = block.timestamp - openedAt;
        caseStatus = T.ST_NONE;
        uint256 left = unanswered();
        if (left > 0) forgiven += left;
        _callback(c, abi.encodeWithSignature("closeCase(address,uint256,uint256)", address(0), id, took));
    }

    // ---- enforcement ----

    function _judge(Config memory c, LogRecord calldata log_) internal {
        T.Rx memory rx;
        rx.caseId = log_.topic1;
        rx.patient = address(uint160(log_.topic2));
        bytes memory sig;
        (rx.code, rx.action, rx.amount, rx.evidenceHash, rx.deadline, sig) =
            abi.decode(log_.data, (bytes32, uint8, uint256, bytes32, uint64, bytes));

        // Replay and stale-case guard: only the active, still-undecided case can be treated.
        if (rx.caseId != caseId || caseStatus != T.ST_OPEN || rx.patient != c.patient) {
            return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_STALE_CASE, 0);
        }
        address signer = T.recover(T.digest(c.originChainId, c.board, rx), sig);
        if (signer == address(0) || signer != c.diagnoser) {
            return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_BAD_SIGNER, 0);
        }
        if (block.timestamp > rx.deadline) return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_EXPIRED, 0);

        if (rx.action == T.RX_PAGE_HUMAN) {
            if (rx.amount != 0) return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_NONZERO_PAGE, 0);
            return _verdict(c, rx.caseId, T.ST_HUMAN_NEEDED, T.OK_PAGED, 0);
        }
        if (rx.action != T.RX_TOP_UP) return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_ACTION, 0);

        if (rx.amount == 0 || rx.amount > c.perCaseCap) return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_CASE_CAP, 0);
        uint256 day = block.timestamp / 1 days;
        uint256 today = day == spentDay ? spentToday : 0;
        if (today + rx.amount > c.dailyCap) return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_DAY_CAP, 0);
        if (lastPaidAt != 0 && block.timestamp - lastPaidAt < c.cooldown) {
            return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_COOLDOWN, 0);
        }
        if (address(this).balance < rx.amount + c.minSelfReserve) {
            return _verdict(c, rx.caseId, T.ST_OPEN, T.NO_RESERVE, 0);
        }
        // Same-chain refill is a direct call, not a Reactive-to-Reactive callback.
        try IDepositTo(address(SYSTEM)).depositTo{value: rx.amount}(c.patient) {
            spentDay = day;
            spentToday = today + rx.amount;
            lastPaidAt = uint64(block.timestamp);
            treatedAt = uint64(block.timestamp);
            _verdict(c, rx.caseId, T.ST_TREATED, T.OK_TOPPED_UP, rx.amount);
        } catch {
            _verdict(c, rx.caseId, T.ST_OPEN, T.NO_DEPOSIT_FAILED, 0);
        }
    }

    /// `status == ST_OPEN` means "rejected, nothing changed".
    function _verdict(Config memory c, uint256 id, uint8 status, bytes32 reason, uint256 spent) internal {
        if (status != T.ST_OPEN) caseStatus = status;
        emit Verdict(id, status, reason, spent);
        _callback(
            c,
            abi.encodeWithSignature(
                "recordOutcome(address,uint256,uint8,bytes32,uint256)", address(0), id, status, reason, spent
            )
        );
    }

    function _callback(Config memory c, bytes memory payload) internal {
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: c.originChainId, recipient: c.board, gasLimit: CALLBACK_GAS, payload: payload
            })
        );
    }

    function _cron(bool on) internal {
        Config memory c = cfg;
        cronOn = on;
        if (on) {
            SYSTEM.subscribe(
                block.chainid, c.cronContract, c.cronTopic0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
            );
        } else {
            SYSTEM.unsubscribe(
                block.chainid, c.cronContract, c.cronTopic0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
            );
        }
    }
}
