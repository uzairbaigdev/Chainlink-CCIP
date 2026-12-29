// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import { CCIPMessenger } from "../src/CCIPMessenger.sol";
import { MockCCIPRouter } from "../src/mocks/MockCCIPRouter.sol";
import { Client } from "../src/interfaces/ICCIP.sol";

/// @dev Minimal subset of Foundry's cheatcode interface, declared locally so
///      this project has zero external dependencies.
interface Vm {
    function prank(address msgSender) external;
    function deal(address account, uint256 newBalance) external;
    function expectRevert(bytes4 revertData) external;
    function expectRevert(bytes calldata revertData) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData, address emitter) external;
}

/// @title CCIPMessengerTest
/// @notice Tests for sending/receiving CCIP messages with a mock Router:
///         fee handling and refunds, allowlists, forged-message protection,
///         owner controls, and a full cross-chain round trip.
contract CCIPMessengerTest {
    Vm internal constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);

    // Fake CCIP chain selectors for the two simulated chains.
    uint64 internal constant CHAIN_A = 111;
    uint64 internal constant CHAIN_B = 222;
    uint64 internal constant CHAIN_C = 333;

    uint256 internal constant FEE = 0.01 ether;

    MockCCIPRouter internal routerA;
    MockCCIPRouter internal routerB;
    CCIPMessenger internal messengerA; // lives on "chain A"
    CCIPMessenger internal messengerB; // lives on "chain B"

    address internal alice = address(0xA11CE);
    address internal stranger = address(0x57A9E9);

    event MessageSent(
        bytes32 indexed messageId, uint64 indexed destinationChainSelector, address receiver, string text, uint256 fee
    );
    event MessageReceived(bytes32 indexed messageId, uint64 indexed sourceChainSelector, address sender, string text);

    receive() external payable { }

    function setUp() public {
        routerA = new MockCCIPRouter(FEE);
        routerB = new MockCCIPRouter(FEE);
        messengerA = new CCIPMessenger(address(routerA));
        messengerB = new CCIPMessenger(address(routerB));

        // Lane A -> B is open for sending...
        routerA.setChainSupported(CHAIN_B, true);
        messengerA.allowlistDestinationChain(CHAIN_B, true);
        // ...and B accepts messages from A sent by messengerA.
        messengerB.allowlistSourceChain(CHAIN_A, true);
        messengerB.allowlistSender(address(messengerA), true);

        vm.deal(alice, 10 ether);
    }

    function _assertEq(uint256 a, uint256 b, string memory message) internal pure {
        require(a == b, message);
    }

    function _assertTrue(bool condition, string memory message) internal pure {
        require(condition, message);
    }

    // ---------------------------------------------------------------------
    // Sending
    // ---------------------------------------------------------------------

    function test_SendMessage_HappyPathAndRefund() public {
        uint256 aliceBefore = alice.balance;

        vm.prank(alice);
        bytes32 messageId =
            messengerA.sendMessage{ value: FEE + 0.005 ether }(CHAIN_B, address(messengerB), "Hello from chain A");

        // The mock Router recorded exactly what was sent.
        _assertTrue(messageId != bytes32(0), "message id returned");
        _assertTrue(routerA.lastMessageId() == messageId, "router recorded id");
        _assertEq(routerA.lastDestinationChainSelector(), CHAIN_B, "destination recorded");
        _assertTrue(routerA.lastReceiver() == address(messengerB), "receiver recorded");
        _assertEq(routerA.lastFeePaid(), FEE, "router collected only the fee");

        // Alice paid exactly the fee; the excess was refunded.
        _assertEq(alice.balance, aliceBefore - FEE, "excess refunded to sender");
        _assertEq(address(messengerA).balance, 0, "messenger keeps nothing");
    }

    function test_SendMessage_EmitsMessageSent() public {
        // The mock's message id is deterministic: first send on this router.
        bytes32 expectedId = keccak256(abi.encode(address(routerA), uint256(1), CHAIN_B, abi.encode("gm cross-chain")));

        vm.expectEmit(true, true, false, true, address(messengerA));
        emit MessageSent(expectedId, CHAIN_B, address(messengerB), "gm cross-chain", FEE);

        vm.prank(alice);
        messengerA.sendMessage{ value: FEE }(CHAIN_B, address(messengerB), "gm cross-chain");
    }

    function test_SendMessage_GetFeeQuotesRouterFee() public view {
        _assertEq(messengerA.getFee(CHAIN_B, address(messengerB), "hi"), FEE, "quoted fee");
    }

    function test_SendMessage_NonAllowlistedChainReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.DestinationChainNotAllowlisted.selector, CHAIN_C));
        messengerA.sendMessage{ value: FEE }(CHAIN_C, address(messengerB), "anyone there?");
    }

    function test_SendMessage_UnsupportedChainReverts() public {
        // Owner allowlists the chain, but the Router has no lane to it.
        messengerA.allowlistDestinationChain(CHAIN_C, true);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.DestinationChainNotSupported.selector, CHAIN_C));
        messengerA.sendMessage{ value: FEE }(CHAIN_C, address(messengerB), "anyone there?");
    }

    function test_SendMessage_InsufficientFeeReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.InsufficientFee.selector, FEE, FEE - 1));
        messengerA.sendMessage{ value: FEE - 1 }(CHAIN_B, address(messengerB), "too cheap");
    }

    function test_SendMessage_ZeroReceiverReverts() public {
        vm.prank(alice);
        vm.expectRevert(CCIPMessenger.ZeroAddress.selector);
        messengerA.sendMessage{ value: FEE }(CHAIN_B, address(0), "to nobody");
    }

    function test_SendMessage_AfterAllowlistRemovalReverts() public {
        messengerA.allowlistDestinationChain(CHAIN_B, false);

        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.DestinationChainNotAllowlisted.selector, CHAIN_B));
        messengerA.sendMessage{ value: FEE }(CHAIN_B, address(messengerB), "lane closed");
    }

    // ---------------------------------------------------------------------
    // Receiving
    // ---------------------------------------------------------------------

    function test_Receive_AllowlistedChainAndSenderStoresMessage() public {
        bytes32 messageId = routerB.deliver(address(messengerB), CHAIN_A, address(messengerA), "Hello from chain A");

        require(
            keccak256(bytes(messengerB.lastReceivedMessage())) == keccak256(bytes("Hello from chain A")),
            "message stored"
        );
        _assertTrue(messengerB.lastMessageId() == messageId, "message id stored");
        _assertEq(messengerB.lastSourceChainSelector(), CHAIN_A, "source chain stored");
        _assertTrue(messengerB.lastSender() == address(messengerA), "sender stored");
    }

    function test_Receive_EmitsMessageReceived() public {
        bytes32 expectedId =
            keccak256(abi.encode(address(messengerB), CHAIN_A, address(messengerA), "ping", block.timestamp));

        vm.expectEmit(true, true, false, true, address(messengerB));
        emit MessageReceived(expectedId, CHAIN_A, address(messengerA), "ping");

        routerB.deliver(address(messengerB), CHAIN_A, address(messengerA), "ping");
    }

    function test_Receive_NonAllowlistedSenderReverts() public {
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.SenderNotAllowlisted.selector, stranger));
        routerB.deliver(address(messengerB), CHAIN_A, stranger, "trust me bro");
    }

    function test_Receive_NonAllowlistedSourceChainReverts() public {
        vm.expectRevert(abi.encodeWithSelector(CCIPMessenger.SourceChainNotAllowlisted.selector, CHAIN_C));
        routerB.deliver(address(messengerB), CHAIN_C, address(messengerA), "from nowhere");
    }

    function test_Receive_NonRouterCallerReverts() public {
        // A forged message submitted directly, bypassing the Router.
        Client.Any2EVMMessage memory forged = Client.Any2EVMMessage({
            messageId: keccak256("forged"),
            sourceChainSelector: CHAIN_A,
            sender: abi.encode(address(messengerA)),
            data: abi.encode("forged message"),
            destTokenAmounts: new Client.EVMTokenAmount[](0)
        });

        vm.prank(stranger);
        vm.expectRevert(CCIPMessenger.OnlyRouter.selector);
        messengerB.ccipReceive(forged);
    }

    // ---------------------------------------------------------------------
    // Owner controls
    // ---------------------------------------------------------------------

    function test_OnlyOwnerManagesAllowlists() public {
        vm.prank(alice);
        vm.expectRevert(CCIPMessenger.NotOwner.selector);
        messengerA.allowlistDestinationChain(CHAIN_C, true);

        vm.prank(alice);
        vm.expectRevert(CCIPMessenger.NotOwner.selector);
        messengerB.allowlistSourceChain(CHAIN_C, true);

        vm.prank(alice);
        vm.expectRevert(CCIPMessenger.NotOwner.selector);
        messengerB.allowlistSender(stranger, true);
    }

    function test_Withdraw_OnlyOwnerAndPaysOut() public {
        vm.deal(address(messengerA), 1 ether);

        vm.prank(alice);
        vm.expectRevert(CCIPMessenger.NotOwner.selector);
        messengerA.withdraw();

        uint256 ownerBefore = address(this).balance;
        messengerA.withdraw(); // test contract is the owner
        _assertEq(address(messengerA).balance, 0, "messenger drained");
        _assertEq(address(this).balance, ownerBefore + 1 ether, "owner received funds");
    }

    function test_Constructor_ZeroRouterReverts() public {
        vm.expectRevert(CCIPMessenger.ZeroAddress.selector);
        new CCIPMessenger(address(0));
    }

    // ---------------------------------------------------------------------
    // End to end
    // ---------------------------------------------------------------------

    function test_EndToEnd_SendOnChainAReceiveOnChainB() public {
        // 1. Alice sends from chain A through messengerA + routerA.
        vm.prank(alice);
        bytes32 messageId = messengerA.sendMessage{ value: FEE }(CHAIN_B, address(messengerB), "Cross-chain hello!");

        // 2. Chainlink's network delivers it on chain B: routerB calls
        //    messengerB.ccipReceive with the sender recorded as messengerA.
        string memory deliveredText = abi.decode(routerA.lastData(), (string));
        routerB.deliver(address(messengerB), CHAIN_A, address(messengerA), deliveredText);

        // 3. The message arrived intact on chain B.
        require(
            keccak256(bytes(messengerB.lastReceivedMessage())) == keccak256(bytes("Cross-chain hello!")),
            "message delivered end to end"
        );
        _assertTrue(messengerB.lastSender() == address(messengerA), "original sender preserved");
        _assertTrue(messageId == routerA.lastMessageId(), "send id matches router record");
    }
}
