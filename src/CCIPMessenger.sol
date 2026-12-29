// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { Client, IRouterClient, IAny2EVMMessageReceiver } from "./interfaces/ICCIP.sol";

/// @title CCIPMessenger
/// @author Uzair Baig
/// @notice Send and receive text messages across blockchains with Chainlink CCIP.
/// @dev One deployment of this contract lives on each chain. To send, call
///      {sendMessage} with the destination chain's CCIP selector and the
///      receiver contract's address on that chain, attaching enough native
///      token (ETH) to cover the CCIP fee — any excess is refunded. Chainlink's
///      decentralized oracle network then delivers the message to the receiver
///      contract on the destination chain, whose Router calls {ccipReceive}.
///
///      Security is allowlist-based, following Chainlink's recommended pattern:
///      the owner explicitly allowlists destination chains (for sending),
///      source chains and sender contracts (for receiving). {ccipReceive} also
///      verifies the caller really is this chain's CCIP Router, so nobody can
///      forge an incoming "cross-chain" message.
contract CCIPMessenger is IAny2EVMMessageReceiver {
    /// @notice This chain's Chainlink CCIP Router.
    IRouterClient public immutable router;

    /// @notice Account that manages the allowlists and can withdraw fees.
    address public owner;

    /// @notice Destination chain selectors this contract may send to.
    mapping(uint64 chainSelector => bool) public allowlistedDestinationChains;

    /// @notice Source chain selectors this contract may receive from.
    mapping(uint64 chainSelector => bool) public allowlistedSourceChains;

    /// @notice Sender contracts (on their source chains) allowed to message us.
    mapping(address sender => bool) public allowlistedSenders;

    /// @notice The most recently received message and its metadata.
    string public lastReceivedMessage;
    bytes32 public lastMessageId;
    uint64 public lastSourceChainSelector;
    address public lastSender;

    event MessageSent(
        bytes32 indexed messageId, uint64 indexed destinationChainSelector, address receiver, string text, uint256 fee
    );
    event MessageReceived(bytes32 indexed messageId, uint64 indexed sourceChainSelector, address sender, string text);
    event DestinationChainAllowlisted(uint64 indexed chainSelector, bool allowed);
    event SourceChainAllowlisted(uint64 indexed chainSelector, bool allowed);
    event SenderAllowlisted(address indexed sender, bool allowed);
    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);
    event Withdrawn(address indexed to, uint256 amount);

    error NotOwner();
    error ZeroAddress();
    error DestinationChainNotAllowlisted(uint64 chainSelector);
    error DestinationChainNotSupported(uint64 chainSelector);
    error SourceChainNotAllowlisted(uint64 chainSelector);
    error SenderNotAllowlisted(address sender);
    error OnlyRouter();
    error InsufficientFee(uint256 required, uint256 provided);
    error RefundFailed();
    error WithdrawFailed();

    modifier onlyOwner() {
        if (msg.sender != owner) revert NotOwner();
        _;
    }

    /// @param router_ Address of this chain's Chainlink CCIP Router.
    ///        Router addresses are chain-specific; look yours up in the
    ///        Chainlink CCIP documentation under "Supported Networks".
    constructor(address router_) {
        if (router_ == address(0)) revert ZeroAddress();
        router = IRouterClient(router_);
        owner = msg.sender;
        emit OwnershipTransferred(address(0), msg.sender);
    }

    /// @notice Accept native token so the contract can be funded for CCIP fees.
    receive() external payable { }

    // ---------------------------------------------------------------------
    // Sending
    // ---------------------------------------------------------------------

    /// @notice Quote the CCIP fee for sending a text message.
    /// @param destinationChainSelector CCIP selector of the destination chain.
    /// @param receiver Receiver contract address on the destination chain.
    /// @param text Message text.
    /// @return fee Fee in this chain's native token (wei).
    function getFee(uint64 destinationChainSelector, address receiver, string calldata text)
        external
        view
        returns (uint256 fee)
    {
        return router.getFee(destinationChainSelector, _buildMessage(receiver, text));
    }

    /// @notice Send a text message to a receiver contract on another chain.
    /// @dev Attach at least the CCIP fee as `msg.value`; any excess is
    ///      refunded to the caller in the same transaction.
    /// @param destinationChainSelector CCIP selector of the destination chain.
    /// @param receiver Receiver contract address on the destination chain.
    /// @param text Message text.
    /// @return messageId Unique CCIP identifier of the sent message.
    function sendMessage(uint64 destinationChainSelector, address receiver, string calldata text)
        external
        payable
        returns (bytes32 messageId)
    {
        if (receiver == address(0)) revert ZeroAddress();
        if (!allowlistedDestinationChains[destinationChainSelector]) {
            revert DestinationChainNotAllowlisted(destinationChainSelector);
        }
        if (!router.isChainSupported(destinationChainSelector)) {
            revert DestinationChainNotSupported(destinationChainSelector);
        }

        Client.EVM2AnyMessage memory message = _buildMessage(receiver, text);
        uint256 fee = router.getFee(destinationChainSelector, message);
        if (msg.value < fee) revert InsufficientFee(fee, msg.value);

        messageId = router.ccipSend{ value: fee }(destinationChainSelector, message);
        emit MessageSent(messageId, destinationChainSelector, receiver, text, fee);

        uint256 excess = msg.value - fee;
        if (excess > 0) {
            (bool refunded,) = payable(msg.sender).call{ value: excess }("");
            if (!refunded) revert RefundFailed();
        }
    }

    /// @dev Builds a data-only CCIP message paying fees in the native token.
    function _buildMessage(address receiver, string calldata text)
        internal
        pure
        returns (Client.EVM2AnyMessage memory)
    {
        return Client.EVM2AnyMessage({
            receiver: abi.encode(receiver),
            data: abi.encode(text),
            tokenAmounts: new Client.EVMTokenAmount[](0),
            feeToken: address(0), // pay the fee in the native gas token
            extraArgs: "" // default destination gas limit
        });
    }

    // ---------------------------------------------------------------------
    // Receiving
    // ---------------------------------------------------------------------

    /// @notice Called by this chain's CCIP Router when a message arrives.
    /// @dev Reverts unless the caller is the Router, the source chain is
    ///      allowlisted, and the sender contract is allowlisted.
    /// @param message The delivered CCIP message.
    function ccipReceive(Client.Any2EVMMessage calldata message) external override {
        if (msg.sender != address(router)) revert OnlyRouter();
        if (!allowlistedSourceChains[message.sourceChainSelector]) {
            revert SourceChainNotAllowlisted(message.sourceChainSelector);
        }
        address sender = abi.decode(message.sender, (address));
        if (!allowlistedSenders[sender]) revert SenderNotAllowlisted(sender);

        string memory text = abi.decode(message.data, (string));
        lastReceivedMessage = text;
        lastMessageId = message.messageId;
        lastSourceChainSelector = message.sourceChainSelector;
        lastSender = sender;

        emit MessageReceived(message.messageId, message.sourceChainSelector, sender, text);
    }

    // ---------------------------------------------------------------------
    // Owner administration
    // ---------------------------------------------------------------------

    /// @notice Allow or disallow sending to a destination chain.
    function allowlistDestinationChain(uint64 chainSelector, bool allowed) external onlyOwner {
        allowlistedDestinationChains[chainSelector] = allowed;
        emit DestinationChainAllowlisted(chainSelector, allowed);
    }

    /// @notice Allow or disallow receiving from a source chain.
    function allowlistSourceChain(uint64 chainSelector, bool allowed) external onlyOwner {
        allowlistedSourceChains[chainSelector] = allowed;
        emit SourceChainAllowlisted(chainSelector, allowed);
    }

    /// @notice Allow or disallow a sender contract on its source chain.
    function allowlistSender(address sender, bool allowed) external onlyOwner {
        if (sender == address(0)) revert ZeroAddress();
        allowlistedSenders[sender] = allowed;
        emit SenderAllowlisted(sender, allowed);
    }

    /// @notice Withdraw the contract's native-token balance to the owner.
    function withdraw() external onlyOwner {
        uint256 amount = address(this).balance;
        (bool sent,) = payable(owner).call{ value: amount }("");
        if (!sent) revert WithdrawFailed();
        emit Withdrawn(owner, amount);
    }

    function transferOwnership(address newOwner) external onlyOwner {
        if (newOwner == address(0)) revert ZeroAddress();
        emit OwnershipTransferred(owner, newOwner);
        owner = newOwner;
    }
}
