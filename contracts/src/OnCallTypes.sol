// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// Shared constants and the prescription digest. Both chains must compute the same digest.
library OnCallTypes {
    // Treatments. B (pay destination debt on the origin chain) is reserved and not enabled in the MVP.
    uint8 internal constant RX_TOP_UP = 1; // A: refill the patient's reserve on Reactive
    uint8 internal constant RX_PAY_DEST = 2; // B: reserved, rejected
    uint8 internal constant RX_PAGE_HUMAN = 3; // C: spend nothing, page a human

    // Case status as recorded on the case board.
    uint8 internal constant ST_NONE = 0;
    uint8 internal constant ST_OPEN = 1;
    uint8 internal constant ST_TREATED = 2;
    uint8 internal constant ST_HUMAN_NEEDED = 3;
    uint8 internal constant ST_RECOVERED = 4;

    // Outcome reasons (bytes32 short strings, readable in explorers).
    bytes32 internal constant OK_TOPPED_UP = "TOPPED_UP";
    bytes32 internal constant OK_PAGED = "PAGED_NO_SPEND";
    bytes32 internal constant NO_STALE_CASE = "REJECT_STALE_CASE";
    bytes32 internal constant NO_BAD_SIGNER = "REJECT_BAD_SIGNER";
    bytes32 internal constant NO_EXPIRED = "REJECT_EXPIRED";
    bytes32 internal constant NO_ACTION = "REJECT_ACTION";
    bytes32 internal constant NO_CASE_CAP = "REJECT_CASE_CAP";
    bytes32 internal constant NO_DAY_CAP = "REJECT_DAY_CAP";
    bytes32 internal constant NO_COOLDOWN = "REJECT_COOLDOWN";
    bytes32 internal constant NO_RESERVE = "REJECT_SELF_RESERVE";
    bytes32 internal constant NO_NONZERO_PAGE = "REJECT_PAGE_AMOUNT";
    bytes32 internal constant NO_DEPOSIT_FAILED = "REJECT_DEPOSIT_FAILED";
    bytes32 internal constant ESC_STILL_DOWN = "ESCALATE_STILL_DOWN";
    bytes32 internal constant ESC_NO_DIAGNOSIS = "ESCALATE_NO_DIAGNOSIS";

    struct Rx {
        uint256 caseId;
        address patient;
        bytes32 code; // diagnosis code, e.g. "LOW_RESERVES", "TOPIC0_MISMATCH"
        uint8 action;
        uint256 amount; // wei of the Reactive native token, 0 for RX_PAGE_HUMAN
        bytes32 evidenceHash; // keccak256 of the evidence file (MCP tool inputs and outputs + model verdict)
        uint64 deadline; // unix seconds
    }

    function digest(uint256 boardChainId, address board, Rx memory rx) internal pure returns (bytes32) {
        bytes32 inner = keccak256(
            abi.encode(
                "OnCall.Rx.v1", boardChainId, board, rx.caseId, rx.patient, rx.code, rx.action, rx.amount,
                rx.evidenceHash, rx.deadline
            )
        );
        return keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", inner));
    }

    /// Returns address(0) for malformed or malleable signatures instead of reverting.
    function recover(bytes32 digest_, bytes memory sig) internal pure returns (address) {
        if (sig.length != 65) return address(0);
        bytes32 r;
        bytes32 s;
        uint8 v;
        assembly {
            r := mload(add(sig, 0x20))
            s := mload(add(sig, 0x40))
            v := byte(0, mload(add(sig, 0x60)))
        }
        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0) return address(0);
        if (v != 27 && v != 28) return address(0);
        return ecrecover(digest_, v, r, s);
    }
}
