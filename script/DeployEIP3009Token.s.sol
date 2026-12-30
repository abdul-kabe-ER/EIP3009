// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {EIP3009Token} from "../src/EIP3009Token.sol";

/// @notice Minimal Foundry cheatcode interface (forge-std use nahi kiya).
interface Vm {
    function startBroadcast() external;
    function stopBroadcast() external;
}

/// @notice Deploy: forge script script/DeployEIP3009Token.s.sol --rpc-url <RPC> --broadcast
contract DeployEIP3009Token {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function run() external returns (EIP3009Token token) {
        vm.startBroadcast();
        token = new EIP3009Token(1_000_000e18);
        vm.stopBroadcast();
    }
}
