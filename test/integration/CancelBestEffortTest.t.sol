// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.34;

import {Vm} from "forge-std/Vm.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {AmendTestBase} from "./AmendTestBase.sol";
import {BazaarTypes} from "../../src/libraries/BazaarTypes.sol";
import {MetaTxLib} from "../../src/libraries/MetaTxLib.sol";
import {OrderManagementLib} from "../../src/libraries/OrderManagementLib.sol";
import {OrderView} from "../OrderView.sol";

/// @title CancelBestEffortTest
/// @notice A best-effort cancel (bit 192 of a cancelOrders id) is skipped, and reported by
///         OrderCancelSkipped, when its order is already canceled or filled or has expired, and
///         the rest of the batch goes through. A terminal order still holding a keeper bounty is
///         refunded, not skipped. An id naming no order, or another user's, reverts the batch
///         whatever the flag; the flag is part of the signed id list.
contract CancelBestEffortTest is AmendTestBase {
    uint256 constant B = 1e18; // a $1 keeper bounty

    function _flagged(uint256 orderId) internal pure returns (uint256) {
        return orderId | BazaarTypes.CANCEL_BEST_EFFORT_BIT;
    }

    function _three(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory out) {
        out = new uint256[](3);
        out[0] = a;
        out[1] = b;
        out[2] = c;
    }

    /// @dev Alice's two bids and one ask, all well funded.
    function _ladder() internal returns (uint256 bidHigh, uint256 bidLow, uint256 ask) {
        _deposit(alice, 100_000 * BAZAAR_SCALE);
        bidHigh = _placeLimit(alice, true, SIZE, 49_000 * BAZAAR_SCALE);
        bidLow = _placeLimit(alice, true, SIZE, 48_000 * BAZAAR_SCALE);
        ask = _placeLimit(alice, false, SIZE, 51_000 * BAZAAR_SCALE);
    }

    /// @dev Bob sells `size` into alice's best bid.
    function _bobSells(uint256 size) internal {
        _deposit(bob, 100_000 * BAZAAR_SCALE);
        _roll(1);
        _placeLimit(bob, false, size, 47_000 * BAZAAR_SCALE);
    }

    function _cancelAs(address user, uint256[] memory ids) internal {
        vm.prank(user);
        pair.cancelOrders(ids, 0, 0, 0, "", "");
    }

    function _skips(Vm.Log[] memory logs) internal pure returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == BazaarTypes.OrderCancelSkipped.selector) ++n;
        }
    }

    function _skipReason(Vm.Log[] memory logs, uint256 orderId, address owner)
        internal
        returns (BazaarTypes.CancelSkipReason r)
    {
        uint256 n;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] != BazaarTypes.OrderCancelSkipped.selector) continue;
            if (uint256(logs[i].topics[2]) != orderId) continue;
            assertEq(address(uint160(uint256(logs[i].topics[3]))), owner, "skip names the owner");
            r = abi.decode(logs[i].data, (BazaarTypes.CancelSkipReason));
            ++n;
        }
        assertEq(n, 1, "exactly one skip reported for the order");
    }

    /// @dev OrderUpdated logs reporting `orderId` canceled by its owner.
    function _ownerCancels(Vm.Log[] memory logs, uint256 orderId) internal pure returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] != BazaarTypes.OrderUpdated.selector) continue;
            if (uint256(logs[i].topics[2]) != orderId) continue;
            BazaarTypes.OrderUpdatePayload memory p = abi.decode(logs[i].data, (BazaarTypes.OrderUpdatePayload));
            if (p.action == BazaarTypes.OrderAction.Canceled && p.cancelReason == BazaarTypes.CancelReason.Owner) ++n;
        }
    }

    function _live(uint256 orderId) internal view returns (bool) {
        BazaarTypes.Order memory o = OrderView.order(pair, orderId);
        return o.canceledBlock == 0 && o.filledBlock == 0;
    }

    // ---------------------------- the race the flag is for ----------------------------

    /// @notice A taker fills one quote before the maker's cancel lands: with the flag the filled
    ///         quote is skipped and the other two are canceled, leaving the book empty.
    function test_filledQuote_flagged_cancelsTheRest() public {
        (uint256 bidHigh, uint256 bidLow, uint256 ask) = _ladder();
        _bobSells(SIZE);
        assertGt(OrderView.order(pair, bidHigh).filledBlock, 0, "fixture: the high bid filled");

        vm.recordLogs();
        _cancelAs(alice, _three(_flagged(bidHigh), _flagged(bidLow), _flagged(ask)));
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(
            uint8(_skipReason(logs, bidHigh, alice)), uint8(BazaarTypes.CancelSkipReason.Inactive), "filled: inactive"
        );
        assertEq(_skips(logs), 1, "one skip");
        assertEq(_ownerCancels(logs, bidLow) + _ownerCancels(logs, ask), 2, "the other two canceled");
        assertEq(_ownerCancels(logs, bidHigh), 0, "the filled bid is not reported canceled");
        assertEq(_canceledBlock(bidHigh), 0, "and not stamped canceled");
        assertGt(_canceledBlock(bidLow), 0, "low bid canceled");
        assertGt(_canceledBlock(ask), 0, "ask canceled");
        _assertSideWellFormed(true, 0);
        _assertSideWellFormed(false, 0);
        (, uint256 count,,) = lens.getUserActiveLimitOrders(address(pair), alice);
        assertEq(count, 0, "no live order left in the set");
    }

    /// @notice Without the flag the same cancel reverts whole, and the two quotes it meant to pull
    ///         stay in the book.
    function test_filledQuote_unflagged_revertsAndLeavesTheRestOpen() public {
        (uint256 bidHigh, uint256 bidLow, uint256 ask) = _ladder();
        _bobSells(SIZE);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderIsNotActive.selector, bidHigh)
        );
        pair.cancelOrders(_three(bidHigh, bidLow, ask), 0, 0, 0, "", "");
        assertTrue(_live(bidLow) && _inBook(bidLow), "low bid still rests");
        assertTrue(_live(ask) && _inBook(ask), "ask still rests");
    }

    /// @notice A partly filled order is still live: a flagged cancel cancels its remainder.
    function test_partlyFilled_flagged_cancelsTheRemainder() public {
        (uint256 bidHigh,,) = _ladder();
        _bobSells(SIZE / 2);
        assertEq(_filledSize(bidHigh), SIZE / 2, "fixture: half filled");

        vm.recordLogs();
        _cancelAs(alice, _one(_flagged(bidHigh)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(_skips(logs), 0, "not skipped");
        assertEq(_ownerCancels(logs, bidHigh), 1, "canceled");
        assertFalse(_inBook(bidHigh), "out of the book");
        (uint256[] memory live,, uint256 longExposure,) = lens.getUserActiveLimitOrders(address(pair), alice);
        assertEq(live.length, 2, "the low bid and the ask still live");
        assertEq(longExposure, 48_000 * SIZE, "only the low bid's exposure on the long side");
    }

    /// @notice A quote canceled earlier — here by its owner — is skipped as inactive.
    function test_alreadyCanceled_flagged_skippedAsInactive() public {
        (uint256 bidHigh, uint256 bidLow,) = _ladder();
        _cancelAs(alice, _one(bidHigh));
        uint64 stamped = _canceledBlock(bidHigh);
        _roll(1);

        vm.recordLogs();
        _cancelAs(alice, _two(_flagged(bidHigh), _flagged(bidLow)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint8(_skipReason(logs, bidHigh, alice)), uint8(BazaarTypes.CancelSkipReason.Inactive), "inactive");
        assertEq(_canceledBlock(bidHigh), stamped, "the first stamp stands");
        assertGt(_canceledBlock(bidLow), 0, "the other bid canceled");
    }

    /// @notice An expired quote is skipped as expired and left as its expiry left it; without the
    ///         flag it reverts the batch.
    function test_expired_flagged_skippedAsExpired() public {
        _deposit(alice, 100_000 * BAZAAR_SCALE);
        BazaarTypes.OrderSpec memory s = _limitSpec(true, SIZE, 48_500 * BAZAAR_SCALE);
        s.expirationBlock = uint64(vm.getBlockNumber()) + BazaarTypes.MIN_ORDER_LIFETIME_BLOCKS;
        bytes[] memory pu = _freshPrice();
        vm.prank(alice);
        pair.createOrder(s, _hintsNone(), pu, 0, 0, 0, "", "");
        uint256 shortLived = _lastCreatedOrderId(pair);
        uint256 other = _placeLimit(alice, true, SIZE, 48_000 * BAZAAR_SCALE);
        _roll(BazaarTypes.MIN_ORDER_LIFETIME_BLOCKS + 1);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderAlreadyExpired.selector, shortLived)
        );
        pair.cancelOrders(_two(shortLived, other), 0, 0, 0, "", "");

        vm.recordLogs();
        _cancelAs(alice, _two(_flagged(shortLived), _flagged(other)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint8(_skipReason(logs, shortLived, alice)), uint8(BazaarTypes.CancelSkipReason.Expired), "expired");
        assertEq(_canceledBlock(shortLived), 0, "not stamped canceled");
        assertTrue(_inBook(shortLived), "still linked, for a walk or a prune to remove");
        assertGt(_canceledBlock(other), 0, "the live bid canceled");
    }

    /// @notice A stop the TP/SL fence ended while it still holds its bounty is refunded by a
    ///         flagged cancel, not skipped; once refunded, the next flagged cancel skips it.
    function test_deadStopWithBounty_flagged_refundsThenSkips() public {
        _openPosition(bob, carol, true, BTC / 10);
        _approveWallet(bob, B);
        uint256 sl = _placeStopLoss(bob, false, BTC / 10, _withBounty(48_000 * BAZAAR_SCALE, B), 500);
        _deposit(dave, 60_000 * BAZAAR_SCALE);
        _placeLimit(bob, false, BTC / 10, 49_000 * BAZAAR_SCALE);
        _roll(2);
        _placeLimit(dave, true, BTC / 10, 51_000 * BAZAAR_SCALE);
        assertGt(_canceledBlock(sl), 0, "fixture: the fence ended the stop");
        uint256 owedBefore = _escrowOwed(bob);

        vm.recordLogs();
        _cancelAs(bob, _one(_flagged(sl)));
        assertEq(_skips(vm.getRecordedLogs()), 0, "a refund is not a skip");
        assertEq(_escrowOwed(bob) - owedBefore, B, "bounty refunded to the owner");

        vm.recordLogs();
        _cancelAs(bob, _one(_flagged(sl)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint8(_skipReason(logs, sl, bob)), uint8(BazaarTypes.CancelSkipReason.Inactive), "then skipped");
        assertEq(_escrowOwed(bob) - owedBefore, B, "nothing refunded twice");
    }

    /// @notice A flagged cancel of a live trigger order cancels it as an unflagged one does: the
    ///         stop's slot is cleared and its bounty returned.
    function test_liveStopWithBounty_flagged_cancels() public {
        _openPosition(bob, carol, true, BTC / 10);
        _approveWallet(bob, B);
        uint256 sl = _placeStopLoss(bob, false, BTC / 10, _withBounty(48_000 * BAZAAR_SCALE, B), 500);
        uint256 owedBefore = _escrowOwed(bob);

        _cancelAs(bob, _one(_flagged(sl)));
        assertGt(_canceledBlock(sl), 0, "canceled");
        assertEq(_stopLossOrderId(bob), 0, "slot cleared");
        assertEq(_escrowOwed(bob) - owedBefore, B, "bounty returned");
    }

    /// @notice A batch whose every cancel is skipped succeeds and changes nothing.
    function test_allSkipped_succeedsAndChangesNothing() public {
        (uint256 bidHigh,,) = _ladder();
        _bobSells(SIZE);
        bytes32 links = _links();
        BazaarTypes.RestingTally memory t0 = lens.restingTally(address(pair), alice);

        vm.recordLogs();
        _cancelAs(alice, _one(_flagged(bidHigh)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(_skips(logs), 1, "skipped");
        assertEq(logs.length, 1, "and nothing else reported");
        assertEq(_links(), links, "the book's links stand");
        BazaarTypes.RestingTally memory t1 = lens.restingTally(address(pair), alice);
        assertEq(t1.bidLimitNotional, t0.bidLimitNotional, "the bid tally stands");
        assertEq(t1.askLimitNotional, t0.askLimitNotional, "the ask tally stands");
    }

    /// @notice cancelOrders stays open on a terminated pair, flag included: a flagged batch skips
    ///         the order already canceled and cancels the one still resting.
    function test_terminatedPair_flagged_skipsAndCancels() public {
        _deposit(alice, 100_000 * BAZAAR_SCALE);
        uint256 gone = _placeLimit(alice, true, SIZE, 49_000 * BAZAAR_SCALE);
        uint256 resting = _placeLimit(alice, true, SIZE, 48_000 * BAZAAR_SCALE);
        _cancelAs(alice, _one(gone));

        vm.prank(pair.umaContract());
        pair.fixSettlementPrice(50_000 * BAZAAR_SCALE);
        pair.finalizeTermination();
        assertTrue(pair.isPairTerminated(), "fixture: terminated");

        vm.recordLogs();
        _cancelAs(alice, _two(_flagged(gone), _flagged(resting)));
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint8(_skipReason(logs, gone, alice)), uint8(BazaarTypes.CancelSkipReason.Inactive), "skipped");
        assertGt(_canceledBlock(resting), 0, "the resting bid canceled");
    }

    // ---------------------------- what the flag does not excuse ----------------------------

    /// @notice An id naming no order, or another user's order, reverts the batch with the flag
    ///         set, and the cancels listed before it unwind.
    function test_notFoundOrNotOwner_flagged_stillRevert() public {
        (uint256 bidHigh,,) = _ladder();
        _deposit(bob, 100_000 * BAZAAR_SCALE);
        uint256 bobs = _placeLimit(bob, true, SIZE, 47_000 * BAZAAR_SCALE);

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, uint256(999_999))
        );
        pair.cancelOrders(_two(_flagged(bidHigh), _flagged(999_999)), 0, 0, 0, "", "");

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                OrderManagementLib.OrderManagementLib__RequestorIsNotOrderOwner.selector, bobs, alice
            )
        );
        pair.cancelOrders(_two(_flagged(bidHigh), _flagged(bobs)), 0, 0, 0, "", "");

        assertTrue(_live(bidHigh) && _inBook(bidHigh), "alice's bid still rests");
        assertTrue(_live(bobs) && _inBook(bobs), "bob's bid untouched");
    }

    /// @notice Only bit 192 is the flag: an id with any other bit set above the order id names no
    ///         order.
    function test_otherHighBits_nameNoOrder() public {
        (uint256 bidHigh,,) = _ladder();
        uint256 word = _flagged(bidHigh) | (uint256(1) << 193);
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                OrderManagementLib.OrderManagementLib__OrderNotFound.selector, bidHigh | (uint256(1) << 193)
            )
        );
        pair.cancelOrders(_one(word), 0, 0, 0, "", "");

        word = bidHigh | (uint256(1) << 64);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, word));
        pair.cancelOrders(_one(word), 0, 0, 0, "", "");
        assertTrue(_live(bidHigh), "still live");
    }

    // ---------------------------- relayed ----------------------------

    function _sign(uint256[] memory ids, uint256 pk, uint256 nonce, uint256 deadline, uint256 fee)
        internal
        view
        returns (bytes memory)
    {
        bytes32 structHash = keccak256(
            abi.encode(MetaTxLib.CANCEL_ORDERS_TYPEHASH, keccak256(abi.encodePacked(ids)), nonce, deadline, fee)
        );
        bytes32 digest = MessageHashUtils.toTypedDataHash(pair.DOMAIN_SEPARATOR(), structHash);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest);
        return abi.encodePacked(r, s, v);
    }

    /// @dev A funded signer with one resting bid at 49k and one ask at 51k.
    function _signerWithQuotes() internal returns (address signer, uint256 pk, uint256 bid, uint256 ask) {
        (signer, pk) = makeAddrAndKey("maker");
        usdc.mint(signer, 1_000_000 * USDC_SCALE);
        _deposit(signer, 100_000 * BAZAAR_SCALE);
        bid = _placeLimit(signer, true, SIZE, 49_000 * BAZAAR_SCALE);
        ask = _placeLimit(signer, false, SIZE, 51_000 * BAZAAR_SCALE);
    }

    /// @notice As signed, a relayed batch skips the quote a taker filled, cancels the other, and
    ///         consumes the nonce.
    function test_relayed_flagged_skipsAndCancelsTheRest() public {
        (address signer, uint256 pk, uint256 bid, uint256 ask) = _signerWithQuotes();
        _deposit(bob, 100_000 * BAZAAR_SCALE);
        _roll(1);
        _placeLimit(bob, false, SIZE, 47_000 * BAZAAR_SCALE);
        assertGt(OrderView.order(pair, bid).filledBlock, 0, "fixture: the bid filled");

        uint256[] memory ids = _two(_flagged(bid), _flagged(ask));
        uint256 nonce = pair.metaTxNonces(signer);
        uint256 deadline = vm.getBlockTimestamp() + MetaTxLib.MAX_DEADLINE_WINDOW;
        bytes memory sig = _sign(ids, pk, nonce, deadline, 0);

        vm.recordLogs();
        vm.prank(seq);
        pair.cancelOrders(ids, nonce, deadline, 0, sig, "");
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(uint8(_skipReason(logs, bid, signer)), uint8(BazaarTypes.CancelSkipReason.Inactive), "bid skipped");
        assertGt(_canceledBlock(ask), 0, "ask canceled for the signer");
        assertEq(pair.metaTxNonces(signer), nonce + 1, "nonce consumed");
    }

    /// @notice A relayed batch carrying a fee that both skips and cancels pays the fee once, from
    ///         the signer's wallet, never from the bucket.
    function test_relayed_feeWithSkipAndCancel() public {
        (address signer, uint256 pk, uint256 bid, uint256 ask) = _signerWithQuotes();
        _deposit(bob, 100_000 * BAZAAR_SCALE);
        _roll(1);
        _placeLimit(bob, false, SIZE, 47_000 * BAZAAR_SCALE);
        assertGt(OrderView.order(pair, bid).filledBlock, 0, "fixture: the bid filled");

        uint256[] memory ids = _two(_flagged(bid), _flagged(ask));
        uint256 nonce = pair.metaTxNonces(signer);
        uint256 deadline = vm.getBlockTimestamp() + MetaTxLib.MAX_DEADLINE_WINDOW;
        uint256 fee = MetaTxLib.MAX_RELAYER_FEE;
        bytes memory sig = _sign(ids, pk, nonce, deadline, fee);
        vm.prank(signer);
        usdc.approve(address(pair), fee * USDC_SCALE / BAZAAR_SCALE);
        uint256 walletBefore = usdc.balanceOf(signer);
        uint256 collateralBefore = _posCollateral(signer);
        uint256 owedBefore = _escrowOwed(seq);

        vm.recordLogs();
        vm.prank(seq);
        pair.cancelOrders(ids, nonce, deadline, fee, sig, "");
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assertEq(_skips(logs), 1, "the filled bid skipped");
        assertEq(_ownerCancels(logs, ask), 1, "the ask canceled");
        assertEq(walletBefore - usdc.balanceOf(signer), fee * USDC_SCALE / BAZAAR_SCALE, "fee from the wallet");
        assertEq(_posCollateral(signer), collateralBefore, "not from the bucket");
        assertEq(_escrowOwed(seq) - owedBefore, fee, "owed to the relayer once");
        assertEq(pair.metaTxNonces(signer), nonce + 1, "nonce consumed");
    }

    /// @notice A relayed batch whose every cancel is skipped still consumes the nonce and pays the
    ///         relayer: the fee is for carrying the batch, not for its effect.
    function test_relayed_allSkipped_paysTheFeeAndConsumesTheNonce() public {
        (address signer, uint256 pk, uint256 bid,) = _signerWithQuotes();
        uint256[] memory plain = _one(bid);
        vm.prank(signer);
        pair.cancelOrders(plain, 0, 0, 0, "", "");

        uint256[] memory ids = _one(_flagged(bid));
        uint256 nonce = pair.metaTxNonces(signer);
        uint256 deadline = vm.getBlockTimestamp() + MetaTxLib.MAX_DEADLINE_WINDOW;
        uint256 fee = BAZAAR_SCALE / 2;
        bytes memory sig = _sign(ids, pk, nonce, deadline, fee);
        vm.prank(signer);
        usdc.approve(address(pair), fee * USDC_SCALE / BAZAAR_SCALE);
        uint256 walletBefore = usdc.balanceOf(signer);
        uint256 owedBefore = _escrowOwed(seq);

        vm.recordLogs();
        vm.prank(seq);
        pair.cancelOrders(ids, nonce, deadline, fee, sig, "");

        assertEq(_skips(vm.getRecordedLogs()), 1, "the one cancel skipped");
        assertEq(walletBefore - usdc.balanceOf(signer), fee * USDC_SCALE / BAZAAR_SCALE, "fee pulled from the wallet");
        assertEq(_escrowOwed(seq) - owedBefore, fee, "and owed to the relayer");
        assertEq(pair.metaTxNonces(signer), nonce + 1, "nonce consumed");
    }

    /// @notice A batch signed with the flag cannot have it cleared by its relayer: the list no
    ///         longer matches the signature, so a different signer recovers, who owns none of the
    ///         orders. The cancel would apply either way, so the signature is what refuses it.
    function test_relayed_flagCannotBeCleared() public {
        (address signer, uint256 pk, uint256 bid,) = _signerWithQuotes();
        uint256[] memory ids = _one(_flagged(bid));
        uint256 nonce = pair.metaTxNonces(signer);
        uint256 deadline = vm.getBlockTimestamp() + MetaTxLib.MAX_DEADLINE_WINDOW;
        bytes memory sig = _sign(ids, pk, nonce, deadline, 0);

        ids[0] = bid;
        vm.prank(seq);
        vm.expectPartialRevert(OrderManagementLib.OrderManagementLib__RequestorIsNotOrderOwner.selector);
        pair.cancelOrders(ids, nonce, deadline, 0, sig, "");
        assertTrue(_live(bid), "nothing canceled");
    }

    /// @notice A batch signed without the flag cannot be given one by its relayer, for the same
    ///         reason.
    function test_relayed_flagCannotBeAdded() public {
        (address signer, uint256 pk, uint256 bid,) = _signerWithQuotes();
        uint256[] memory ids = _one(bid);
        uint256 nonce = pair.metaTxNonces(signer);
        uint256 deadline = vm.getBlockTimestamp() + MetaTxLib.MAX_DEADLINE_WINDOW;
        bytes memory sig = _sign(ids, pk, nonce, deadline, 0);

        ids[0] = _flagged(bid);
        vm.prank(seq);
        vm.expectPartialRevert(OrderManagementLib.OrderManagementLib__RequestorIsNotOrderOwner.selector);
        pair.cancelOrders(ids, nonce, deadline, 0, sig, "");
        assertTrue(_live(bid), "nothing canceled");
    }

    // ---------------------------- lens ----------------------------

    function test_lens_bestEffortCancelId() public view {
        assertEq(lens.bestEffortCancelId(7), 7 | BazaarTypes.CANCEL_BEST_EFFORT_BIT);
        assertEq(lens.bestEffortCancelId(type(uint64).max) >> 192, 1, "exactly the flag above the id");
        assertEq(lens.bestEffortCancelId(7) & type(uint64).max, 7, "the id below it");
    }
}
