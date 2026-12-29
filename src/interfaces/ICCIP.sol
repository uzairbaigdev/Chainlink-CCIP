// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @title Client
/// @notice Local declarations of the Chainlink CCIP message structs.
/// @dev These mirror the shapes used by Chainlink's official CCIP contracts
///      (`Client.EVM2AnyMessage`, `Client.Any2EVMMessage`, ...) so this
///      project can talk to a real CCIP Router without vendoring the whole
///      Chainlink codebase. The struct field order matters: it is part of
///      the ABI the Router expects.
library Client {
    /// @notice A token and amount pair attached to a CCIP message.
    struct EVMTokenAmount {
        address token;
        uint256 amount;
    }

    /// @notice A message sent from this chain to another chain.
    /// @param receiver ABI-encoded receiver address on the destination chain.
    /// @param data Arbitrary payload delivered to the receiver.
    /// @param tokenAmounts Tokens sent along with the message (empty for data-only).
    /// @param feeToken Token used to pay the CCIP fee. `address(0)` means
    ///        the native gas token of the source chain (e.g. ETH).
    /// @param extraArgs Extra CCIP arguments (e.g. destination gas limit).
    ///        Empty bytes means "use the defaults".
    struct EVM2AnyMessage {
        bytes receiver;
        bytes data;
        EVMTokenAmount[] tokenAmounts;
        address feeToken;
        bytes extraArgs;
    }

    /// @notice A message received from another chain.
    /// @param messageId Unique identifier assigned by CCIP.
    /// @param sourceChainSelector CCIP chain selector of the source chain.
    /// @param sender ABI-encoded sender address on the source chain.
    /// @param data Payload sent by the sender.
    /// @param destTokenAmounts Tokens delivered with the message on this chain.
    struct Any2EVMMessage {
        bytes32 messageId;
        uint64 sourceChainSelector;
        bytes sender;
        bytes data;
        EVMTokenAmount[] destTokenAmounts;
    }
}

/// @title IRouterClient
/// @notice The subset of the Chainlink CCIP Router interface this project uses.
/// @dev Every CCIP-enabled chain has one Router contract. Its address is
///      chain-specific; see the Chainlink CCIP documentation ("Supported
///      Networks") for the Router address and chain selector of each lane.
interface IRouterClient {
    /// @notice Send a message to another chain through CCIP.
    /// @param destinationChainSelector CCIP chain selector of the destination.
    /// @param message The message to send.
    /// @return messageId Unique identifier of the sent message.
    function ccipSend(uint64 destinationChainSelector, Client.EVM2AnyMessage calldata message)
        external
        payable
        returns (bytes32 messageId);

    /// @notice Quote the fee for sending a message.
    /// @param destinationChainSelector CCIP chain selector of the destination.
    /// @param message The message that would be sent.
    /// @return fee Fee amount, denominated in `message.feeToken`
    ///         (the native gas token when `feeToken` is `address(0)`).
    function getFee(uint64 destinationChainSelector, Client.EVM2AnyMessage calldata message)
        external
        view
        returns (uint256 fee);

    /// @notice Whether this Router can send to the given destination chain.
    function isChainSupported(uint64 destinationChainSelector) external view returns (bool);
}

/// @title IAny2EVMMessageReceiver
/// @notice Implemented by contracts that receive CCIP messages.
/// @dev The destination chain's Router calls {ccipReceive} when a message
///      arrives. Implementations must check that `msg.sender` really is the
///      Router, otherwise anyone could forge "cross-chain" messages.
interface IAny2EVMMessageReceiver {
    /// @notice Called by the CCIP Router when a message arrives.
    /// @param message The delivered message.
    function ccipReceive(Client.Any2EVMMessage calldata message) external;
}

/// @title IERC20
/// @notice Minimal ERC-20 interface, for paying CCIP fees in a token or for
///         attaching token transfers to messages in future extensions.
interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}
