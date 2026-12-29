// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { CCIPMessenger } from "../src/CCIPMessenger.sol";

/// @dev Minimal subset of Foundry's cheatcode interface, declared locally so
///      this project has zero external dependencies.
interface Vm {
    function startBroadcast() external;
    function stopBroadcast() external;
    function envAddress(string calldata name) external returns (address);
    function envOr(string calldata name, uint256 defaultValue) external returns (uint256);
    function envOr(string calldata name, address defaultValue) external returns (address);
}

/// @title DeployCCIPMessenger
/// @notice Deploys CCIPMessenger against a chain's Chainlink CCIP Router.
/// @dev The Router address and chain selectors are different on every chain.
///      Look them up in the Chainlink CCIP documentation under
///      "Supported Networks" for the lane you want (for example a testnet
///      lane such as Sepolia -> Avalanche Fuji), then deploy once per chain:
///
///        # On the source chain
///        ROUTER_ADDRESS=<source chain Router> \
///        DESTINATION_CHAIN_SELECTOR=<destination selector> \
///        forge script script/DeployCCIPMessenger.s.sol:DeployCCIPMessenger \
///          --rpc-url <source RPC> --private-key $PRIVATE_KEY --broadcast
///
///        # On the destination chain (after the source deployment exists)
///        ROUTER_ADDRESS=<destination chain Router> \
///        SOURCE_CHAIN_SELECTOR=<source selector> \
///        ALLOWLISTED_SENDER=<CCIPMessenger address on the source chain> \
///        forge script script/DeployCCIPMessenger.s.sol:DeployCCIPMessenger \
///          --rpc-url <destination RPC> --private-key $PRIVATE_KEY --broadcast
///
///      Optional env vars (skipped when unset/zero):
///        DESTINATION_CHAIN_SELECTOR - allowlist a chain to send to
///        SOURCE_CHAIN_SELECTOR      - allowlist a chain to receive from
///        ALLOWLISTED_SENDER         - allowlist a sender contract
contract DeployCCIPMessenger {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    function run() external returns (CCIPMessenger messenger) {
        address router = vm.envAddress("ROUTER_ADDRESS");
        uint64 destinationChainSelector = uint64(vm.envOr("DESTINATION_CHAIN_SELECTOR", uint256(0)));
        uint64 sourceChainSelector = uint64(vm.envOr("SOURCE_CHAIN_SELECTOR", uint256(0)));
        address allowlistedSender = vm.envOr("ALLOWLISTED_SENDER", address(0));

        vm.startBroadcast();
        messenger = new CCIPMessenger(router);
        if (destinationChainSelector != 0) {
            messenger.allowlistDestinationChain(destinationChainSelector, true);
        }
        if (sourceChainSelector != 0) {
            messenger.allowlistSourceChain(sourceChainSelector, true);
        }
        if (allowlistedSender != address(0)) {
            messenger.allowlistSender(allowlistedSender, true);
        }
        vm.stopBroadcast();
    }
}
