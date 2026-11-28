// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {ISystemContract} from "reactive-lib/interfaces/ISystemContract.sol";

/// Local stand-in for the Reactive system contract (0x8888...8888). It only models what OnCall relies on:
/// subscriptions, queued callbacks, per-contract debt, and depositTo. It is NOT the real network.
contract MockSystem {
    struct Sub {
        address subscriber;
        address emitter;
        uint256 topic0;
        bool active;
    }

    struct Cb {
        address from;
        address recipient;
        bytes payload;
    }

    Sub[] public subs;
    Cb[] public queue;
    uint256 public head;
    mapping(address => uint256) public debt;
    mapping(address => uint256) public reserve;
    bool public depositBroken;

    receive() external payable {}

    function subscribe(uint256, address emitter, uint256 topic0, uint256, uint256, uint256) external {
        subs.push(Sub(msg.sender, emitter, topic0, true));
    }

    function unsubscribe(uint256, address emitter, uint256 topic0, uint256, uint256, uint256) external {
        for (uint256 i; i < subs.length; ++i) {
            Sub storage s = subs[i];
            if (s.subscriber == msg.sender && s.emitter == emitter && s.topic0 == topic0) s.active = false;
        }
    }

    function requestCallbackV_1_0(ISystemContract.CallbackConfiguration_V_1_0 memory c) external {
        queue.push(Cb(msg.sender, c.recipient, c.payload));
    }

    function depositTo(address target) external payable {
        require(!depositBroken, "deposit broken");
        uint256 d = debt[target];
        if (msg.value >= d) {
            debt[target] = 0;
            reserve[target] += msg.value - d;
        } else {
            debt[target] = d - msg.value;
        }
    }

    function setDebt(address target, uint256 amount) external {
        debt[target] = amount;
    }

    function setDepositBroken(bool b) external {
        depositBroken = b;
    }

    function subCount() external view returns (uint256) {
        return subs.length;
    }

    function pending() external view returns (uint256) {
        return queue.length - head;
    }

    function pop() external returns (Cb memory cb) {
        cb = queue[head++];
    }
}
