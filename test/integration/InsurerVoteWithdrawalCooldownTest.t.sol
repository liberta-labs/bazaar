// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.34;

import {IntegrationBase} from "./IntegrationBase.sol";
import {BazaarPairTerminator} from "../../src/BazaarPairTerminator.sol";
import {BazaarTypes} from "../../src/libraries/BazaarTypes.sol";
import {InsuranceVaultLib} from "../../src/libraries/InsuranceVaultLib.sol";

/// @notice The withdrawal cooldown is no shorter than the furthest a bare insurer proposal's cutoff
///         may sit from its filing, so an insurer who answers such a proposal with a withdrawal
///         request cannot redeem before the cutoff: the request is still cooling down in the last
///         second before limbo, and limbo refuses it from then on. A request filed before the
///         proposal is not held.
contract InsurerVoteWithdrawalCooldownTest is IntegrationBase {
    uint256 constant INSURER_BOND_USDC = 1_000 * 1e6; // mirror of INSURER_TERMINATION_BOND_USDC
    uint64 constant MAX_LEAD = 14 days; // mirror of INSURER_TERMINATION_MAX_LEAD
    uint64 constant MATURITY = 4 days; // mirror of INSURER_SHARE_MATURITY_PERIOD

    BazaarPairTerminator terminator;

    /// @dev The deployer's stake carries every vote; bob is the insurer who does not vote. Both
    ///      deposits age past the share maturity so the deployer's can propose and vote.
    function setUp() public override {
        super.setUp();
        terminator = factory.pairTerminator();
        _depositInsurance(deployer, 20_000 * BAZAAR_SCALE);
        _depositInsurance(bob, 1_000 * BAZAAR_SCALE);
        vm.warp(vm.getBlockTimestamp() + MATURITY + 1);
    }

    /// @dev The deployer files a bare proposal for `cutoffTs`, votes its whole stake and schedules
    ///      the pair.
    function _scheduleByVote(uint64 cutoffTs) internal {
        vm.startPrank(deployer);
        usdc.approve(address(terminator), INSURER_BOND_USDC);
        bytes32 id = terminator.proposeInsurerTermination(address(pair), cutoffTs);
        terminator.voteForInsurerTermination(address(pair), id, pair.insuranceShares(deployer));
        vm.stopPrank();
        terminator.executeInsurerTermination(address(pair), id);
        assertEq(pair.scheduledTerminationTs(), cutoffTs, "the vote scheduled the pair");
    }

    function _requestAll(address user) internal {
        uint256 shares = pair.insuranceShares(user);
        vm.prank(user);
        pair.requestInsuranceWithdrawal(shares, 0, 0, 0, "", "");
    }

    function _expectRedemptionRefused(address user, bytes memory err) internal {
        bytes[] memory pu = _freshPrice();
        uint256 fee = oracle.getUpdateFee(pu.length);
        vm.deal(user, fee);
        vm.prank(user);
        vm.expectRevert(err);
        pair.executeInsuranceWithdrawal{value: fee}(pu, 0, 0, 0, "", "");
    }

    /// @notice A request filed in the second a bare proposal names the furthest cutoff it may is
    ///         still cooling down a lead and a second before that cutoff, and is refused by limbo
    ///         from the next second.
    function test_requestFiledWithABareProposal_cannotRedeemBeforeItsCutoff() public {
        uint64 cutoffTs = uint64(vm.getBlockTimestamp()) + MAX_LEAD;

        // The mirror is the contract's bound: a cutoff one second further is refused.
        vm.prank(deployer);
        vm.expectRevert(
            abi.encodeWithSelector(
                BazaarPairTerminator.BazaarPairTerminator__InsurerCutoffTooLate.selector, cutoffTs + 1, cutoffTs
            )
        );
        terminator.proposeInsurerTermination(address(pair), cutoffTs + 1);

        _requestAll(bob);
        _scheduleByVote(cutoffTs);

        vm.warp(cutoffTs - BazaarTypes.LIMBO_LEAD - 1);
        _expectRedemptionRefused(
            bob, abi.encodeWithSelector(InsuranceVaultLib.InsuranceVaultLib__CooldownNotElapsed.selector)
        );

        vm.warp(cutoffTs - BazaarTypes.LIMBO_LEAD);
        _expectRedemptionRefused(
            bob,
            abi.encodeWithSelector(
                InsuranceVaultLib.InsuranceVaultLib__PairScheduledForTermination.selector, uint256(cutoffTs)
            )
        );
    }

    /// @notice A request already a day old when the proposal is filed ripens a day before the
    ///         furthest cutoff the proposal may name, and locks its redemption there.
    function test_requestFiledBeforeTheProposal_redeemsAheadOfTheCutoff() public {
        uint256 requestTs = vm.getBlockTimestamp();
        _requestAll(bob);

        vm.warp(requestTs + 1 days);
        uint64 cutoffTs = uint64(vm.getBlockTimestamp()) + MAX_LEAD;
        _scheduleByVote(cutoffTs);

        vm.warp(requestTs + InsuranceVaultLib.INSURANCE_WITHDRAWAL_COOLDOWN);
        assertLt(vm.getBlockTimestamp() + BazaarTypes.LIMBO_LEAD, cutoffTs, "ripe before limbo");
        _executeRedemption(pair, bob, _freshPrice());
        (bool isLocked,,,,) = lens.getInsuranceWithdrawalLock(address(pair), bob);
        assertTrue(isLocked, "the redemption locked ahead of the cutoff");
    }
}
