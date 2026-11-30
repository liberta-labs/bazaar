// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {OrderManagementLib} from "../../src/libraries/OrderManagementLib.sol";
import {BazaarTypes} from "../../src/libraries/BazaarTypes.sol";
import {EnumerableSet} from "@openzeppelin/contracts/utils/structs/EnumerableSet.sol";

/// @notice Drives OrderManagementLib.cancelOrders over real storage: order map, position buckets,
///         the active-limit-order set, and the resting order book. Covers slot-pointer clearing,
///         set removal, book unlinking, reverts, and the best-effort flag.
contract OrderCancelHarness {
    using EnumerableSet for EnumerableSet.UintSet;
    mapping(uint256 => BazaarTypes.Order) internal orders;
    mapping(address => BazaarTypes.PositionBucket) internal positionBuckets;
    mapping(address => EnumerableSet.UintSet) internal userActiveLimitOrders;
    mapping(address => BazaarTypes.RestingTally) internal restingTallies;
    BazaarTypes.OrderBook internal book;
    BazaarTypes.FeeEscrow internal feeEscrow;

    function seed(uint256 id, BazaarTypes.Order calldata o) external {
        orders[id] = o;
        BazaarTypes.OrderType ot = o.orderType;
        if (ot == BazaarTypes.OrderType.Limit || ot == BazaarTypes.OrderType.StopLimit) {
            userActiveLimitOrders[o.creator].add(id);
        } else if (ot == BazaarTypes.OrderType.TakeProfit) {
            positionBuckets[o.creator].takeProfitOrderId = uint64(id);
        } else if (ot == BazaarTypes.OrderType.StopLoss) {
            positionBuckets[o.creator].stopLossOrderId = uint64(id);
        }
    }

    /// @dev Installs a seeded order (inBook = true, prev/next already set in the literal) as a
    ///      side's head so cancel can exercise the unlink path.
    function setBookHead(bool bid, uint64 head, uint64 count) external {
        if (bid) {
            book.bidHead = head;
            book.bidCount = count;
        } else {
            book.askHead = head;
            book.askCount = count;
        }
    }

    /// @dev Cancels one id as its order's creator (address(0) for an id that names no order).
    function cancel(uint256 id, bytes32 pid, uint64 cb) external {
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        this.cancelBatch(orders[id & ~BazaarTypes.CANCEL_BEST_EFFORT_BIT].creator, ids, pid, cb);
    }

    function cancelBatch(address caller, uint256[] calldata ids, bytes32 pid, uint64 cb) external {
        OrderManagementLib.cancelOrders(
            orders, positionBuckets, userActiveLimitOrders, restingTallies, book, feeEscrow, ids, caller, pid, cb
        );
    }

    function setBounty(uint256 id, uint256 amount) external {
        feeEscrow.bounty[id] = amount;
        feeEscrow.total += amount;
    }

    function bounty(uint256 id) external view returns (uint256) {
        return feeEscrow.bounty[id];
    }

    function claimable(address u) external view returns (uint256) {
        return feeEscrow.claimable[u];
    }

    function canceledBlock(uint256 id) external view returns (uint64) {
        return orders[id].canceledBlock;
    }

    function isActiveLimit(address u, uint256 id) external view returns (bool) {
        return userActiveLimitOrders[u].contains(id);
    }

    function tpId(address u) external view returns (uint256) {
        return positionBuckets[u].takeProfitOrderId;
    }

    function slId(address u) external view returns (uint256) {
        return positionBuckets[u].stopLossOrderId;
    }

    function inBook(uint256 id) external view returns (bool) {
        return orders[id].inBook;
    }

    function bookState() external view returns (uint64 bidHead, uint64 askHead, uint64 bidCount, uint64 askCount) {
        return (book.bidHead, book.askHead, book.bidCount, book.askCount);
    }
}

contract OrderCancelTest is Test {
    OrderCancelHarness internal h;
    address internal alice = makeAddr("alice");
    bytes32 constant PID = bytes32("PID");

    function setUp() public {
        h = new OrderCancelHarness();
    }

    function _order(BazaarTypes.OrderType ot, uint64 expiry) internal view returns (BazaarTypes.Order memory o) {
        o.creator = alice;
        o.orderType = ot;
        o.size = 100;
        o.limitPrice = 50_000e18;
        o.expiryBlock = expiry;
    }

    function test_cancelLimit_marksCanceledAndRemovesFromActiveSet() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        assertTrue(h.isActiveLimit(alice, 1), "seeded as active");
        h.cancel(1, PID, 10);
        assertEq(h.canceledBlock(1), 10);
        assertFalse(h.isActiveLimit(alice, 1), "removed from active set");
    }

    function test_cancelStopLimit_removesFromActiveSet() public {
        h.seed(2, _order(BazaarTypes.OrderType.StopLimit, 1000));
        h.cancel(2, PID, 10);
        assertFalse(h.isActiveLimit(alice, 2));
    }

    function test_cancelTakeProfit_clearsSlotPointer() public {
        h.seed(3, _order(BazaarTypes.OrderType.TakeProfit, 1000));
        assertEq(h.tpId(alice), 3);
        h.cancel(3, PID, 10);
        assertEq(h.tpId(alice), 0, "TP slot cleared");
    }

    function test_cancelStopLoss_clearsSlotPointer() public {
        h.seed(4, _order(BazaarTypes.OrderType.StopLoss, 1000));
        h.cancel(4, PID, 10);
        assertEq(h.slId(alice), 0);
    }

    function test_cancelRestingLimit_unlinksFromBook() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 1000);
        o.isLong = true; // bid side
        o.inBook = true; // sole resting node: prevInBook/nextInBook stay 0
        h.seed(5, o);
        h.setBookHead(true, 5, 1);

        h.cancel(5, PID, 10);

        assertEq(h.canceledBlock(5), 10);
        assertFalse(h.inBook(5), "membership flag cleared");
        (uint64 bidHead,, uint64 bidCount,) = h.bookState();
        assertEq(bidHead, 0, "bid head cleared");
        assertEq(bidCount, 0, "bid count decremented");
        assertFalse(h.isActiveLimit(alice, 5), "removed from active set");
    }

    function test_cancel_orderNotFoundReverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, uint256(999))
        );
        h.cancel(999, PID, 10);
    }

    function test_cancel_alreadyCanceledReverts() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 1000);
        o.canceledBlock = 5;
        h.seed(6, o);
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderIsNotActive.selector, uint256(6))
        );
        h.cancel(6, PID, 10);
    }

    function test_cancel_alreadyFilledReverts() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 1000);
        o.filledBlock = 5;
        h.seed(7, o);
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderIsNotActive.selector, uint256(7))
        );
        h.cancel(7, PID, 10);
    }

    function test_cancel_expiredReverts() public {
        h.seed(8, _order(BazaarTypes.OrderType.Limit, 5)); // expires at block 5
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderAlreadyExpired.selector, uint256(8))
        );
        h.cancel(8, PID, 10); // currentBlock 10 > expiry 5
    }

    // ---------------------------- best-effort flag ----------------------------

    function _flag(uint256 id) internal pure returns (uint256) {
        return id | BazaarTypes.CANCEL_BEST_EFFORT_BIT;
    }

    function _ids(uint256 a, uint256 b) internal pure returns (uint256[] memory out) {
        out = new uint256[](2);
        out[0] = a;
        out[1] = b;
    }

    function _ids(uint256 a, uint256 b, uint256 c) internal pure returns (uint256[] memory out) {
        out = new uint256[](3);
        out[0] = a;
        out[1] = b;
        out[2] = c;
    }

    function _expectSkip(uint256 id, BazaarTypes.CancelSkipReason reason) internal {
        vm.expectEmit(true, true, true, true, address(h));
        emit BazaarTypes.OrderCancelSkipped(PID, id, alice, reason);
    }

    function _skips(Vm.Log[] memory logs) internal pure returns (uint256 n) {
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] == BazaarTypes.OrderCancelSkipped.selector) ++n;
        }
    }

    /// @notice A flagged id of a live order cancels it as an unflagged one does: the flag is
    ///         cleared before the id is read, and every event names the bare order id.
    function test_flagged_liveOrder_cancels() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        vm.recordLogs();
        h.cancel(_flag(1), PID, 10);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(h.canceledBlock(1), 10, "canceled");
        assertFalse(h.isActiveLimit(alice, 1), "removed from the set");
        assertEq(_skips(logs), 0, "nothing skipped");
        uint256 updates;
        for (uint256 i; i < logs.length; ++i) {
            if (logs[i].topics[0] != BazaarTypes.OrderUpdated.selector) continue;
            assertEq(uint256(logs[i].topics[2]), 1, "for the bare id");
            ++updates;
        }
        assertEq(updates, 1, "one OrderUpdated");
    }

    function test_flagged_canceled_skippedAsInactive() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 1000);
        o.canceledBlock = 5;
        h.seed(6, o);
        _expectSkip(6, BazaarTypes.CancelSkipReason.Inactive);
        h.cancel(_flag(6), PID, 10);
        assertEq(h.canceledBlock(6), 5, "the earlier stamp stands");
    }

    function test_flagged_filled_skippedAsInactive() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 1000);
        o.filledBlock = 5;
        h.seed(7, o);
        _expectSkip(7, BazaarTypes.CancelSkipReason.Inactive);
        h.cancel(_flag(7), PID, 10);
        assertEq(h.canceledBlock(7), 0, "a filled order is not stamped canceled");
    }

    /// @notice An expired order is skipped as expired and left as expiry left it: not stamped,
    ///         still in its owner's set and still linked, for the walks and prunes that clear
    ///         expired orders.
    function test_flagged_expired_skippedAsExpired_leftInPlace() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 5);
        o.isLong = true;
        o.inBook = true;
        h.seed(8, o);
        h.setBookHead(true, 8, 1);
        _expectSkip(8, BazaarTypes.CancelSkipReason.Expired);
        h.cancel(_flag(8), PID, 10);
        assertEq(h.canceledBlock(8), 0, "not stamped");
        assertTrue(h.isActiveLimit(alice, 8), "still in the set");
        assertTrue(h.inBook(8), "still linked");
        (uint64 bidHead,, uint64 bidCount,) = h.bookState();
        assertEq(bidHead, 8, "head untouched");
        assertEq(bidCount, 1, "count untouched");
    }

    /// @notice An order filled and expired at once reports Inactive: the terminal stamp is the
    ///         reason it cannot fill, whatever the clock says.
    function test_flagged_filledAndExpired_reportsInactive() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.Limit, 5);
        o.filledBlock = 4;
        h.seed(9, o);
        _expectSkip(9, BazaarTypes.CancelSkipReason.Inactive);
        h.cancel(_flag(9), PID, 10);
    }

    /// @notice A terminal order still holding a bounty is refunded, flagged or not, and is not
    ///         reported as skipped; with the bounty gone, the next flagged cancel skips it.
    function test_flagged_deadOrderWithBounty_refundsThenSkips() public {
        BazaarTypes.Order memory o = _order(BazaarTypes.OrderType.StopLoss, 1000);
        o.canceledBlock = 5;
        h.seed(10, o);
        h.setBounty(10, 3e18);

        vm.recordLogs();
        h.cancel(_flag(10), PID, 20);
        assertEq(_skips(vm.getRecordedLogs()), 0, "a refund is not a skip");
        assertEq(h.bounty(10), 0, "bounty released");
        assertEq(h.claimable(alice), 3e18, "to the owner");

        _expectSkip(10, BazaarTypes.CancelSkipReason.Inactive);
        h.cancel(_flag(10), PID, 21);
        assertEq(h.claimable(alice), 3e18, "nothing more to refund");
    }

    /// @notice An expired trigger order never stamped terminal is refunded too, not skipped; once
    ///         its bounty is gone the next flagged cancel skips it as expired.
    function test_flagged_expiredOrderWithBounty_refundsThenSkips() public {
        h.seed(11, _order(BazaarTypes.OrderType.StopLoss, 5));
        h.setBounty(11, 2e18);

        vm.recordLogs();
        h.cancel(_flag(11), PID, 10);
        assertEq(_skips(vm.getRecordedLogs()), 0, "a refund is not a skip");
        assertEq(h.claimable(alice), 2e18, "refunded to the owner");
        assertEq(h.canceledBlock(11), 0, "a refund stamps nothing");

        _expectSkip(11, BazaarTypes.CancelSkipReason.Expired);
        h.cancel(_flag(11), PID, 11);
    }

    /// @notice The flag does not excuse an id naming no order or another user's order.
    function test_flagged_notFoundOrNotOwner_reverts() public {
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, uint256(999))
        );
        h.cancel(_flag(999), PID, 10);

        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        address bob = makeAddr("bob");
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__RequestorIsNotOrderOwner.selector, 1, bob)
        );
        h.cancelBatch(bob, _ids(_flag(1), _flag(1)), PID, 10);
    }

    /// @notice Only bit 192 is the flag: any other bit above the order id leaves an id that names
    ///         no order, flagged or not.
    function test_otherHighBits_nameNoOrder() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        uint256[3] memory junk = [uint256(1) << 64, uint256(1) << 191, uint256(1) << 193];
        for (uint256 i; i < junk.length; ++i) {
            uint256 word = 1 | junk[i];
            vm.expectRevert(abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, word));
            h.cancelBatch(alice, _ids(word, 1), PID, 10);
            vm.expectRevert(abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderNotFound.selector, word));
            h.cancelBatch(alice, _ids(_flag(word), 1), PID, 10);
        }
        assertEq(h.canceledBlock(1), 0, "every refused batch unwound");
    }

    /// @notice A batch mixing a skip with cancels applies the cancels on either side of it.
    function test_batch_skipBetweenCancels() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        BazaarTypes.Order memory filled = _order(BazaarTypes.OrderType.Limit, 1000);
        filled.filledBlock = 5;
        h.seed(2, filled);
        h.seed(3, _order(BazaarTypes.OrderType.TakeProfit, 1000));

        _expectSkip(2, BazaarTypes.CancelSkipReason.Inactive);
        h.cancelBatch(alice, _ids(_flag(1), _flag(2), _flag(3)), PID, 10);
        assertEq(h.canceledBlock(1), 10, "first canceled");
        assertEq(h.canceledBlock(3), 10, "last canceled");
        assertEq(h.tpId(alice), 0, "its slot cleared");
    }

    /// @notice One unflagged failure reverts the batch, the cancels before it included.
    function test_batch_unflaggedFailure_revertsEverything() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        BazaarTypes.Order memory filled = _order(BazaarTypes.OrderType.Limit, 1000);
        filled.filledBlock = 5;
        h.seed(2, filled);

        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderIsNotActive.selector, uint256(2))
        );
        h.cancelBatch(alice, _ids(_flag(1), 2), PID, 10);
        assertEq(h.canceledBlock(1), 0, "the first cancel unwound");
        assertTrue(h.isActiveLimit(alice, 1), "and the order is still in the set");
    }

    /// @notice A duplicate id is judged in turn: the second listing of a just-canceled order
    ///         skips when flagged and reverts the batch when not.
    function test_batch_duplicateId() public {
        h.seed(1, _order(BazaarTypes.OrderType.Limit, 1000));
        _expectSkip(1, BazaarTypes.CancelSkipReason.Inactive);
        h.cancelBatch(alice, _ids(1, _flag(1)), PID, 10);
        assertEq(h.canceledBlock(1), 10, "canceled once");

        h.seed(2, _order(BazaarTypes.OrderType.Limit, 1000));
        vm.expectRevert(
            abi.encodeWithSelector(OrderManagementLib.OrderManagementLib__OrderIsNotActive.selector, uint256(2))
        );
        h.cancelBatch(alice, _ids(_flag(2), 2), PID, 10);
        assertEq(h.canceledBlock(2), 0, "unwound");
    }
}
