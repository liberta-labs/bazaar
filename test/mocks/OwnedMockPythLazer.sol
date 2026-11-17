// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.34;

import {Ownable, Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {MockPythLazer} from "./MockPythLazer.sol";

/// @title OwnedMockPythLazer
/// @notice MockPythLazer with its signer set and fee restricted to an owner, for a public chain where
///         the deployment's own price signer stands in for Pyth's.
/// @dev `verifyUpdate` is MockPythLazer's, which checks an update exactly as Pyth's PythLazer does,
///      so BazaarOracle, and every client that builds, reads or checks updates, works unchanged. Only
///      who may sign differs: signers the owner trusts rather than the ones Pyth administers.
///
///      The base mock leaves its setters open, which only a local chain can afford: on a public one
///      anyone could trust a key of their own and sign any price for every pair. Here only the owner
///      can change the signer set or the fee. Removing a signer's trust stops every update it signed
///      from verifying, archived ones a settlement would read included, so a key is retired only once
///      no pair needs its updates; the settlement paths fall back to the stored price after their
///      grace periods when none verifies.
///
///      Two-step ownership, so handing the role to another key cannot strand it at a mistyped
///      address: BazaarOracle holds the verifier as an immutable, and an ownerless verifier could
///      never rotate a leaked signing key.
contract OwnedMockPythLazer is MockPythLazer, Ownable2Step {
    /// @param fee The fee, in wei, each `verifyUpdate` call must carry
    /// @param initialOwner The address that administers the signer set and the fee
    /// @param initialSigner A signer trusted from deployment with no expiry; zero trusts none
    constructor(uint256 fee, address initialOwner, address initialSigner) MockPythLazer(fee) Ownable(initialOwner) {
        if (initialSigner != address(0)) trustedSignerExpiresAt[initialSigner] = type(uint256).max;
    }

    function setVerificationFee(uint256 fee) public override onlyOwner {
        super.setVerificationFee(fee);
    }

    function updateTrustedSigner(address signer, uint256 expiresAt) public override onlyOwner {
        super.updateTrustedSigner(signer, expiresAt);
    }
}
