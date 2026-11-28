// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// Origin chain. Anyone can ping; the patient reactive contract is expected to answer with a Pong.
contract DemoOrigin {
    event Ping(uint256 indexed n, address indexed sender, uint256 sentAt);

    uint256 public pings;

    function ping() external returns (uint256 n) {
        n = ++pings;
        emit Ping(n, msg.sender, block.timestamp);
    }
}
