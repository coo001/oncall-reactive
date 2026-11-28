// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {AbstractPayer} from "reactive-lib/base/AbstractPayer.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";

/// Destination of the patient's callback. Emits Pong so the watchdog can count answers.
contract DemoDest is AbstractPayer {
    event Pong(uint256 indexed n, address indexed reactiveSender, uint256 receivedAt);

    uint256 public pongs;

    constructor(IPayable callbackProxy_) payable AbstractPayer(callbackProxy_) {}

    /// The first argument is overwritten by the network with the reactive sender.
    function pong(address reactiveSender, uint256 n) external onlyServiceProvider {
        ++pongs;
        emit Pong(n, reactiveSender, block.timestamp);
    }
}
