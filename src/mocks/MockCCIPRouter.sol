// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Client, IRouterClient, IAny2EVMMessageReceiver } from "../interfaces/ICCIP.sol";

/// @title MockCCIPRouter
/// @notice TEST-ONLY stand-in for the Chainlink CCIP Router.
/// @dev ⚠️ Never deploy this to a real network. It simulates just enough of
///      the Router for local tests: quoting a configurable fee, recording
///      sent messages, and delivering a message to a receiver contract on
///      demand via {deliver} — playing the role Chainlink's oracle network
///      and the destination Router play in production.
contract MockCCIPRouter is IRouterClient {
    /// @notice Fee quoted (and charged) for every message, in wei.
    uint256 public fee;

    /// @notice Destination chains this mock pretends to support.
    mapping(uint64 chainSelector => bool) public supportedChains;

    /// @notice Details of the most recent {ccipSend} call, for assertions.
    uint64 public lastDestinationChainSelector;
    address public lastReceiver;
    bytes public lastData;
    uint256 public lastFeePaid;
    bytes32 public lastMessageId;
    uint256 public sendCount;

    error InsufficientFeePaid(uint256 required, uint256 provided);
    error ChainNotSupported(uint64 chainSelector);

    constructor(uint256 fee_) {
        fee = fee_;
    }

    /// @notice Set the fee quoted for subsequent messages.
    function setFee(uint256 fee_) external {
        fee = fee_;
    }

    /// @notice Mark a destination chain as supported (or not).
    function setChainSupported(uint64 chainSelector, bool supported) external {
        supportedChains[chainSelector] = supported;
    }

    /// @inheritdoc IRouterClient
    function isChainSupported(uint64 destinationChainSelector) external view override returns (bool) {
        return supportedChains[destinationChainSelector];
    }

    /// @inheritdoc IRouterClient
    function getFee(uint64, Client.EVM2AnyMessage calldata) external view override returns (uint256) {
        return fee;
    }

    /// @inheritdoc IRouterClient
    /// @dev Records the message and returns a deterministic fake message id.
    ///      The fee stays in this contract, like a real Router would collect it.
    function ccipSend(uint64 destinationChainSelector, Client.EVM2AnyMessage calldata message)
        external
        payable
        override
        returns (bytes32 messageId)
    {
        if (!supportedChains[destinationChainSelector]) revert ChainNotSupported(destinationChainSelector);
        if (msg.value < fee) revert InsufficientFeePaid(fee, msg.value);

        sendCount++;
        messageId = keccak256(abi.encode(address(this), sendCount, destinationChainSelector, message.data));
        lastDestinationChainSelector = destinationChainSelector;
        lastReceiver = abi.decode(message.receiver, (address));
        lastData = message.data;
        lastFeePaid = msg.value;
        lastMessageId = messageId;
    }

    /// @notice Simulate cross-chain delivery: call the receiver's
    ///         {IAny2EVMMessageReceiver-ccipReceive} exactly as the real
    ///         destination Router would.
    /// @param receiver Receiver contract on the "destination chain".
    /// @param sourceChainSelector Selector of the chain the message came from.
    /// @param sender Sender contract address on the source chain.
    /// @param text Message text.
    /// @return messageId The id assigned to the delivered message.
    function deliver(address receiver, uint64 sourceChainSelector, address sender, string calldata text)
        external
        returns (bytes32 messageId)
    {
        messageId = keccak256(abi.encode(receiver, sourceChainSelector, sender, text, block.timestamp));
        Client.Any2EVMMessage memory message = Client.Any2EVMMessage({
            messageId: messageId,
            sourceChainSelector: sourceChainSelector,
            sender: abi.encode(sender),
            data: abi.encode(text),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });
        IAny2EVMMessageReceiver(receiver).ccipReceive(message);
    }
}
