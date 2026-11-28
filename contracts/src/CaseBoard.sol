// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractPayer} from "reactive-lib/base/AbstractPayer.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {OnCallTypes as T} from "./OnCallTypes.sol";

/// Origin-chain ledger of incidents. Cases are opened, judged and closed only by the watchdog's callbacks.
/// The diagnosing model can only post a signed prescription here; it never holds or moves funds.
contract CaseBoard is AbstractPayer {
    struct Case {
        address patient;
        uint8 status;
        uint64 openedAt;
        uint64 closedAt;
        uint64 recoverySeconds;
        uint256 pings;
        uint256 pongs;
        bytes32 code;
        uint8 action;
        uint256 spent;
        bytes32 evidenceHash;
        bytes32 lastReason;
    }

    event CaseOpened(uint256 indexed caseId, address indexed patient, uint256 pings, uint256 pongs, uint256 openedAt);
    event Prescription(
        uint256 indexed caseId,
        address indexed patient,
        bytes32 code,
        uint8 action,
        uint256 amount,
        bytes32 evidenceHash,
        uint64 deadline,
        bytes signature
    );
    event RxRefused(uint256 indexed caseId, bytes32 reason, address recovered);
    event Outcome(uint256 indexed caseId, uint8 status, bytes32 reason, uint256 spent);
    event CaseClosed(uint256 indexed caseId, uint256 recoverySeconds, uint256 closedAt);

    error NotOwner();
    error WatchdogAlreadySet();
    error NotWatchdog(address reactiveSender);

    address public immutable OWNER;
    address public immutable DIAGNOSER;
    address public watchdog;
    mapping(uint256 => Case) public cases;
    mapping(bytes32 => bool) public seenDigest;
    uint256 public caseCount;

    constructor(IPayable callbackProxy_, address diagnoser_) payable AbstractPayer(callbackProxy_) {
        OWNER = msg.sender;
        DIAGNOSER = diagnoser_;
    }

    /// One-time link to the watchdog reactive contract (it is deployed after this board).
    function setWatchdog(address watchdog_) external {
        if (msg.sender != OWNER) revert NotOwner();
        if (watchdog != address(0)) revert WatchdogAlreadySet();
        watchdog = watchdog_;
    }

    modifier onlyWatchdog(address reactiveSender) {
        _onlyServiceProvider();
        if (reactiveSender != watchdog) revert NotWatchdog(reactiveSender);
        _;
    }

    // ---- callbacks from the watchdog (first argument is overwritten by the network) ----

    function openCase(address reactiveSender, uint256 caseId, address patient, uint256 pings, uint256 pongs)
        external
        onlyWatchdog(reactiveSender)
    {
        Case storage c = cases[caseId];
        if (c.status != T.ST_NONE) return; // a redelivered callback must not reopen
        c.patient = patient;
        c.status = T.ST_OPEN;
        c.openedAt = uint64(block.timestamp);
        c.pings = pings;
        c.pongs = pongs;
        ++caseCount;
        emit CaseOpened(caseId, patient, pings, pongs, block.timestamp);
    }

    function recordOutcome(address reactiveSender, uint256 caseId, uint8 status, bytes32 reason, uint256 spent)
        external
        onlyWatchdog(reactiveSender)
    {
        Case storage c = cases[caseId];
        if (c.status == T.ST_NONE || c.status == T.ST_RECOVERED) return;
        c.lastReason = reason;
        if (status != T.ST_OPEN) c.status = status; // a rejection leaves the case open
        c.spent += spent;
        emit Outcome(caseId, status, reason, spent);
    }

    function closeCase(address reactiveSender, uint256 caseId, uint256 recoverySeconds)
        external
        onlyWatchdog(reactiveSender)
    {
        Case storage c = cases[caseId];
        if (c.status == T.ST_NONE || c.status == T.ST_RECOVERED) return;
        c.status = T.ST_RECOVERED;
        c.closedAt = uint64(block.timestamp);
        c.recoverySeconds = uint64(recoverySeconds);
        emit CaseClosed(caseId, recoverySeconds, block.timestamp);
    }

    // ---- posted by the agent (any relayer may carry it; only the signature matters) ----

    /// Never reverts on a bad prescription: a refusal is recorded as an event so it is visible on-chain.
    function submitRx(T.Rx calldata rx, bytes calldata signature) external returns (bool accepted) {
        Case storage c = cases[rx.caseId];
        bytes32 d = T.digest(block.chainid, address(this), rx);
        address signer = T.recover(d, signature);
        bytes32 reason;
        if (c.status != T.ST_OPEN || c.patient != rx.patient) reason = T.NO_STALE_CASE;
        else if (signer == address(0) || signer != DIAGNOSER) reason = T.NO_BAD_SIGNER;
        else if (block.timestamp > rx.deadline) reason = T.NO_EXPIRED;
        else if (seenDigest[d]) reason = T.NO_STALE_CASE;
        if (reason != bytes32(0)) {
            emit RxRefused(rx.caseId, reason, signer);
            return false;
        }
        seenDigest[d] = true;
        c.code = rx.code;
        c.action = rx.action;
        c.evidenceHash = rx.evidenceHash;
        emit Prescription(rx.caseId, rx.patient, rx.code, rx.action, rx.amount, rx.evidenceHash, rx.deadline, signature);
        return true;
    }
}
