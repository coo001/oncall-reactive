// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractReactive} from "reactive-lib/base/AbstractReactive.sol";
import {ISystemContract} from "reactive-lib/interfaces/ISystemContract.sol";

/// The patient: a plain reactive contract that turns every Ping into a Pong callback.
/// `topic0_` is a constructor argument on purpose, so the "wrong topic hash" failure can be deployed as is.
contract PatientRC is AbstractReactive {
    uint256 public immutable ORIGIN_CHAIN_ID;
    address public immutable DEST;
    uint256 public immutable SUBSCRIBED_TOPIC0;
    /// Sized for the proxy's own deduction (see WatchdogRC.CALLBACK_GAS).
    uint64 public constant CALLBACK_GAS = 1_000_000;
    uint256 public reactions;

    constructor(uint256 originChainId_, address origin_, address dest_, uint256 topic0_) payable {
        ORIGIN_CHAIN_ID = originChainId_;
        DEST = dest_;
        SUBSCRIBED_TOPIC0 = topic0_;
        SYSTEM.subscribe(originChainId_, origin_, topic0_, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE);
    }

    function react(LogRecord calldata log_) external onlySystem {
        ++reactions;
        SYSTEM.requestCallbackV_1_0(
            ISystemContract.CallbackConfiguration_V_1_0({
                chainId: ORIGIN_CHAIN_ID,
                recipient: DEST,
                gasLimit: CALLBACK_GAS,
                payload: abi.encodeWithSignature("pong(address,uint256)", address(0), log_.topic1)
            })
        );
    }
}
