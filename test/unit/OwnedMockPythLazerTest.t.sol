// SPDX-License-Identifier: AGPL-3.0-only
pragma solidity 0.8.34;

import {Test} from "forge-std/Test.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {BazaarOracle} from "../../src/BazaarOracle.sol";
import {DeployBazaar} from "../../script/DeployBazaar.s.sol";
import {HelperConfig} from "../../script/HelperConfig.s.sol";
import {LazerUpdate} from "../LazerUpdate.sol";
import {OwnedMockPythLazer} from "../mocks/OwnedMockPythLazer.sol";

/// @dev Exposes the deploy script's check of a verifier that trusts the deployment's own signer.
contract SelfSignedVerifierProbe is DeployBazaar {
    function probe(address pythLazer, address priceSigner) external view {
        _assertVerifierTrustsOnly(pythLazer, priceSigner);
    }
}

/// @notice The verifier the Arbitrum Sepolia config deploys when the deployment signs its own
///         prices: only its owner manages the signer set and the fee, BazaarOracle reads an update
///         its signer signed as it reads Pyth's, and the deploy script accepts it only while it
///         trusts that signer alone.
contract OwnedMockPythLazerTest is Test {
    uint256 internal constant ARBITRUM_SEPOLIA = 421614;
    address internal constant SEPOLIA_PYTH_PRO = 0xACeA761c27A909d4D3895128EBe6370FDE2dF481;
    /// @dev The key Pyth signs its Pro updates with, as its verifier on Arbitrum lists it.
    address internal constant PYTH_PRO_SIGNER = 0x26FB61A864c758AE9fBA027a96010480658385B9;
    uint256 internal constant SIGNER_KEY = uint256(keccak256("bazaar.test.testnet-price-signer"));
    bytes32 internal constant BTC = bytes32(uint256(1));
    uint64 internal constant NOW = 1_800_000_000;

    address internal owner = makeAddr("owner");
    address internal signer;
    OwnedMockPythLazer internal verifier;

    function setUp() public {
        signer = vm.addr(SIGNER_KEY);
        verifier = new OwnedMockPythLazer(0, owner, signer);
        vm.warp(NOW);
    }

    /// @dev A real-time BTC/USD update at `usd` dollars, generated and stamped at NOW, signed with `key`.
    function _btc(uint256 key, int64 usd) internal pure returns (bytes memory) {
        uint64 us = NOW * LazerUpdate.MICROS;
        return LazerUpdate.sign(
            LazerUpdate.payload(us, LazerUpdate.CHANNEL_REAL_TIME, LazerUpdate.feed(BTC, usd * 1e8, 5e8, -8, us)), key
        );
    }

    function _expectNotOwner(address caller) internal {
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, caller));
    }

    // -------------------- The verifier --------------------

    function test_constructor_trustsInitialSignerWithoutExpiry() public {
        assertEq(verifier.owner(), owner, "owner");
        assertEq(verifier.verification_fee(), 0, "no fee");
        assertTrue(verifier.isValidSigner(signer), "signer trusted");
        vm.warp(type(uint64).max);
        assertTrue(verifier.isValidSigner(signer), "trust has no expiry");
    }

    function test_constructor_zeroSignerTrustsNone() public {
        OwnedMockPythLazer empty = new OwnedMockPythLazer(0, owner, address(0));
        assertFalse(empty.isValidSigner(signer), "nobody trusted");
        vm.expectRevert(bytes("invalid signer"));
        empty.verifyUpdate(_btc(SIGNER_KEY, 64_000));
    }

    /// @notice Both setters refuse every caller but the owner: on a public chain an open signer set
    ///         would let anyone sign any price for every pair.
    function testFuzz_setters_refuseNonOwner(address caller) public {
        vm.assume(caller != owner);
        _expectNotOwner(caller);
        verifier.updateTrustedSigner(caller, type(uint256).max);
        _expectNotOwner(caller);
        verifier.setVerificationFee(1);
    }

    function test_verifyUpdate_returnsPayloadAndSigner() public {
        uint64 us = NOW * LazerUpdate.MICROS;
        bytes memory body =
            LazerUpdate.payload(us, LazerUpdate.CHANNEL_REAL_TIME, LazerUpdate.feed(BTC, 64_000e8, 5e8, -8, us));
        (bytes memory payload, address recovered) = verifier.verifyUpdate(LazerUpdate.sign(body, SIGNER_KEY));
        assertEq(payload, body, "payload handed back unchanged");
        assertEq(recovered, signer, "signer recovered");
    }

    /// @notice The owner rotates the key: the new signer's updates verify, the old one's stop,
    ///         archived ones included.
    function test_owner_rotatesSigner() public {
        uint256 nextKey = uint256(keccak256("bazaar.test.testnet-price-signer.next"));
        bytes memory old = _btc(SIGNER_KEY, 64_000);
        vm.startPrank(owner);
        verifier.updateTrustedSigner(vm.addr(nextKey), type(uint256).max);
        verifier.updateTrustedSigner(signer, 0);
        vm.stopPrank();

        verifier.verifyUpdate(_btc(nextKey, 64_000));
        vm.expectRevert(bytes("invalid signer"));
        verifier.verifyUpdate(old);
    }

    // -------------------- Through BazaarOracle --------------------

    function test_oracle_readsSelfSignedPrice() public {
        BazaarOracle oracle = new BazaarOracle(address(verifier));
        (uint256 spot, uint256 low, uint256 high, uint256 publishTime) =
            oracle.verifyAndFetchPrice(BTC, LazerUpdate.one(_btc(SIGNER_KEY, 64_000)), 3);
        assertEq(spot, 64_000e18, "spot at 18 decimals");
        assertEq(low, 63_995e18, "spot less the confidence");
        assertEq(high, 64_005e18, "spot plus the confidence");
        assertEq(publishTime, NOW, "generated now");
    }

    function test_oracle_refusesAnotherSigner() public {
        BazaarOracle oracle = new BazaarOracle(address(verifier));
        vm.expectRevert(bytes("invalid signer"));
        oracle.verifyAndFetchPrice(BTC, LazerUpdate.one(_btc(LazerUpdate.SIGNER_KEY, 64_000)), 3);
    }

    // -------------------- The Sepolia config and the deploy probe --------------------

    /// @notice With SEPOLIA_PRICE_SIGNER set, the config deploys an owned verifier, owned by the
    ///         broadcaster, that trusts that signer and not Pyth's, and charges no fee. A broadcast
    ///         with no explicit signer sends from tx.origin, which a real run sets to its `--sender`.
    function test_sepoliaConfig_withPriceSigner_deploysOwnedVerifier() public {
        vm.chainId(ARBITRUM_SEPOLIA);
        vm.setEnv("SEPOLIA_PRICE_SIGNER", vm.toString(signer));
        HelperConfig config = new HelperConfig();
        vm.setEnv("SEPOLIA_PRICE_SIGNER", vm.toString(address(0)));

        (address pythLazer,,,) = config.activeNetworkConfig();
        assertEq(config.testnetPriceSigner(), signer, "signer recorded");
        assertTrue(pythLazer != SEPOLIA_PYTH_PRO, "not Pyth's verifier");
        OwnedMockPythLazer deployed = OwnedMockPythLazer(pythLazer);
        assertEq(deployed.owner(), tx.origin, "broadcaster owns the verifier");
        assertTrue(deployed.isValidSigner(signer), "trusts the price signer");
        assertFalse(deployed.isValidSigner(PYTH_PRO_SIGNER), "does not trust Pyth's signer");
        assertEq(deployed.verification_fee(), 0, "no fee");
        new SelfSignedVerifierProbe().probe(pythLazer, signer);
    }

    function test_sepoliaConfig_withoutPriceSigner_usesPythPro() public {
        vm.chainId(ARBITRUM_SEPOLIA);
        vm.setEnv("SEPOLIA_PRICE_SIGNER", vm.toString(address(0)));
        HelperConfig config = new HelperConfig();

        (address pythLazer,,,) = config.activeNetworkConfig();
        assertEq(pythLazer, SEPOLIA_PYTH_PRO, "Pyth Pro's verifier");
        assertEq(config.testnetPriceSigner(), address(0), "no signer of its own");
    }

    function test_deployProbe_refusesVerifierNotTrustingTheSigner() public {
        SelfSignedVerifierProbe probe = new SelfSignedVerifierProbe();
        vm.expectRevert(bytes("verifier does not trust the configured price signer"));
        probe.probe(address(verifier), makeAddr("another signer"));
    }

    /// @notice Two trusted sources would let each caller pick whichever price suits its call.
    function test_deployProbe_refusesVerifierTrustingPythToo() public {
        SelfSignedVerifierProbe probe = new SelfSignedVerifierProbe();
        vm.prank(owner);
        verifier.updateTrustedSigner(PYTH_PRO_SIGNER, type(uint256).max);
        vm.expectRevert(bytes("verifier trusts Pyth's signer as well as the configured price signer"));
        probe.probe(address(verifier), signer);
    }
}
