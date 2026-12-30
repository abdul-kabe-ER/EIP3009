// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {EIP3009Token} from "../src/EIP3009Token.sol";

/// @notice Minimal Foundry cheatcode interface (forge-std use nahi kiya).
interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function deal(address, uint256) external;
    function expectRevert(bytes4) external;
    function expectRevert(bytes calldata) external;
    function warp(uint256) external;
    function sign(uint256, bytes32) external returns (uint8, bytes32, bytes32);
    function addr(uint256) external returns (address);
}

contract EIP3009TokenTest {
    Vm internal constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    EIP3009Token internal token;
    uint256 internal constant ALICE_PK = 0xA11CE;
    uint256 internal constant BOB_PK = 0xB0B;
    address internal alice; // authorizer (paisay bhejne wali)
    address internal bob; // payee
    address internal relayer = address(0xBEEF); // gas dene wala teesra banda

    uint256 internal constant VALUE = 100e18;
    bytes32 internal constant NONCE = keccak256("random-nonce-1");

    function setUp() public {
        token = new EIP3009Token(1_000_000e18);
        alice = vm.addr(ALICE_PK);
        bob = vm.addr(BOB_PK);
        token.transfer(alice, 1_000e18);
        vm.warp(1_000); // time window ke beech mein khare hain
    }

    /*//////////////////////////////////////////////////////////////
                                HELPERS
    //////////////////////////////////////////////////////////////*/
    function _signTransfer(uint256 pk, bytes32 nonce, uint256 validAfter, uint256 validBefore)
        internal
        returns (uint8 v, bytes32 r, bytes32 s)
    {
        bytes32 digest = token.hashTransferWithAuthorization(alice, bob, VALUE, validAfter, validBefore, nonce);
        return vm.sign(pk, digest);
    }

    function _assertTrue(bool cond, string memory what) internal pure {
        require(cond, what);
    }

    /*//////////////////////////////////////////////////////////////
                                 TESTS
    //////////////////////////////////////////////////////////////*/
    function testMetadataAndInitialSupply() public view {
        require(keccak256(bytes(token.name())) == keccak256(bytes("Saylani USD")), "name mismatch");
        require(keccak256(bytes(token.symbol())) == keccak256(bytes("sUSD")), "symbol mismatch");
        require(token.totalSupply() == 1_000_000e18, "supply mismatch");
        require(token.balanceOf(alice) == 1_000e18, "alice balance mismatch");
    }

    function testBasicTransferApproveTransferFrom() public {
        vm.prank(alice);
        token.transfer(bob, 10e18);
        require(token.balanceOf(bob) == 10e18, "transfer failed");

        vm.prank(alice);
        token.approve(bob, 5e18);
        vm.prank(bob);
        token.transferFrom(alice, bob, 5e18);
        require(token.balanceOf(bob) == 15e18, "transferFrom failed");
        require(token.allowance(alice, bob) == 0, "allowance not spent");
    }

    function testTransferWithAuthorizationByRelayer() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 0, 2_000);
        // Relayer submit karta hai — alice ne koi transaction nahi bheji, gas relayer ka.
        vm.prank(relayer);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
        require(token.balanceOf(bob) == VALUE, "bob must receive value");
        require(token.balanceOf(alice) == 1_000e18 - VALUE, "alice balance mismatch");
        _assertTrue(token.authorizationState(alice, NONCE), "nonce must be marked used");
    }

    function testTransferWithAuthorizationBytesSignature() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 0, 2_000);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, abi.encodePacked(r, s, v));
        require(token.balanceOf(bob) == VALUE, "bytes-signature version failed");
    }

    function testReplaySameNonceReverts() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 0, 2_000);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
        vm.expectRevert(EIP3009Token.EIP3009Token__AuthorizationAlreadyUsed.selector);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
    }

    function testExpiredAuthorizationReverts() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 0, 2_000);
        vm.warp(2_000); // validBefore par / us ke baad
        vm.expectRevert(EIP3009Token.EIP3009Token__AuthorizationExpired.selector);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
    }

    function testNotYetValidAuthorizationReverts() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 5_000, 9_000);
        // Abhi time 1_000 hai, validAfter 5_000 — abhi valid nahi.
        vm.expectRevert(EIP3009Token.EIP3009Token__AuthorizationNotYetValid.selector);
        token.transferWithAuthorization(alice, bob, VALUE, 5_000, 9_000, NONCE, v, r, s);
    }

    function testInvalidSignatureReverts() public {
        // Bob ne sign kiya lekin paisay alice ke hain — signer != from.
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(BOB_PK, NONCE, 0, 2_000);
        vm.expectRevert(EIP3009Token.EIP3009Token__InvalidSignature.selector);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
    }

    function testReceiveWithAuthorizationByPayee() public {
        bytes32 digest = token.hashReceiveWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_PK, digest);
        vm.prank(bob); // sirf payee khud submit kar sakta hai
        token.receiveWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
        require(token.balanceOf(bob) == VALUE, "receive failed");
    }

    function testReceiveWithAuthorizationRevertsForNonPayee() public {
        bytes32 digest = token.hashReceiveWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(ALICE_PK, digest);
        vm.prank(relayer); // teesra banda front-run nahi kar sakta
        vm.expectRevert(EIP3009Token.EIP3009Token__CallerMustBePayee.selector);
        token.receiveWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
    }

    function testCancelAuthorizationBlocksTransfer() public {
        (uint8 v, bytes32 r, bytes32 s) = _signTransfer(ALICE_PK, NONCE, 0, 2_000);
        // Alice pehle authorization cancel kar deti hai (signed cancel).
        (uint8 cv, bytes32 cr, bytes32 cs) = vm.sign(ALICE_PK, token.hashCancelAuthorization(alice, NONCE));
        token.cancelAuthorization(alice, NONCE, cv, cr, cs);
        _assertTrue(token.authorizationState(alice, NONCE), "canceled nonce must be marked");
        // Ab asal transfer wali signature bhi nahi chalegi.
        vm.expectRevert(EIP3009Token.EIP3009Token__AuthorizationAlreadyUsed.selector);
        token.transferWithAuthorization(alice, bob, VALUE, 0, 2_000, NONCE, v, r, s);
    }

    function testCancelWithWrongSignerReverts() public {
        (uint8 cv, bytes32 cr, bytes32 cs) = vm.sign(BOB_PK, token.hashCancelAuthorization(alice, NONCE));
        vm.expectRevert(EIP3009Token.EIP3009Token__InvalidSignature.selector);
        token.cancelAuthorization(alice, NONCE, cv, cr, cs);
    }
}
