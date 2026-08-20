// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test, console2} from "forge-std/Test.sol";
import {VaultToken} from "../src/VaultToken.sol";
import {MembershipNFT} from "../src/MembershipNFT.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {MockERC20} from "../src/MockERC20.sol";
import {LockVault} from "../src/LockVault.sol";

contract LockVaultTest is Test {
    /*//////////////////////////////////////////////////////////////
                              SETUP
    //////////////////////////////////////////////////////////////*/

    VaultToken public vaultToken;
    MembershipNFT public nft;
    MockPriceFeed public priceFeed;
    MockERC20 public stakingToken;
    LockVault public vault;

    address public admin = makeAddr("admin");
    address public alice = makeAddr("alice");
    address public bob = makeAddr("bob");
    address public treasury = makeAddr("treasury");

    // 1e9 reward tokens per second per 1e18 staked
    uint256 constant BASE_RATE = 1e9;
    int256 constant ETH_PRICE = 2_000 * 1e8; // $2,000

    function setUp() public {
        vm.startPrank(admin);

        vaultToken = new VaultToken(admin);
        nft = new MembershipNFT(admin);
        stakingToken = new MockERC20("Mock WETH", "mWETH");
        priceFeed = new MockPriceFeed(admin, ETH_PRICE, "mWETH / USD");
        vault = new LockVault(admin, address(vaultToken), address(nft), treasury, BASE_RATE);

        vaultToken.setVault(address(vault));
        vault.whitelistToken(address(stakingToken), address(priceFeed));

        vm.stopPrank();

        // Give alice and bob tokens
        stakingToken.mint(alice, 1000 ether);
        stakingToken.mint(bob, 1000 ether);

        vm.prank(alice);
        stakingToken.approve(address(vault), type(uint256).max);
        vm.prank(bob);
        stakingToken.approve(address(vault), type(uint256).max);
    }

    //VaultToken tests
    function test_VaultToken_MintByVault() public {
        //Verify staking then withdrawing causes VaultToken to be minted to user
        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + 30 days);

        uint256 before = vaultToken.balanceOf(alice);
        vm.prank(alice);
        vault.withdraw(0);
        assertGt(vaultToken.balanceOf(alice), before, "should have received rewards");
    }

    function test_VaultToken_CapEnforced() public {
        address fakeVault = makeAddr("fakeVault");
        vm.prank(admin);
        vaultToken.setVault(fakeVault);

        uint256 overCap = vaultToken.MAX_SUPPLY() + 1;
        uint256 available = vaultToken.MAX_SUPPLY() - vaultToken.totalSupply();

        vm.prank(fakeVault);
        vm.expectRevert(abi.encodeWithSelector(VaultToken.VaultToken__SupplyCapExceeded.selector, overCap, available));
        vaultToken.mint(alice, overCap);
    }

    function test_VaultToken_OnlyVault() public {
        vm.prank(alice);
        vm.expectRevert(VaultToken.VaultToken__OnlyVault.selector);
        vaultToken.mint(alice, 1 ether);
    }

    function test_VaultToken_SetVaultZeroAddress() public {
        vm.prank(admin);
        vm.expectRevert(VaultToken.VaultToken__ZeroAddress.selector);
        vaultToken.setVault(address(0));
    }

    //MembershipNFT tests
    function test_NFT_MintAndGetTier() public {
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Gold);

        assertEq(uint8(nft.getTier(alice)), uint8(MembershipNFT.Tier.Gold));
        assertTrue(nft.hasMembership(alice));
    }

    function test_NFT_OnePerAddress() public {
        vm.startPrank(admin);
        nft.mint(alice, MembershipNFT.Tier.Bronze);

        vm.expectRevert(abi.encodeWithSelector(MembershipNFT.MembershipNFT__AlreadyHasMembership.selector, alice));
        nft.mint(alice, MembershipNFT.Tier.Silver);
        vm.stopPrank();
    }

    function test_NFT_GetTier_Reverts_NoMembership() public {
        vm.expectRevert(abi.encodeWithSelector(MembershipNFT.MembershipNFT__NoMembership.selector, alice));
        nft.getTier(alice);
    }

    function test_NFT_Soulbound_TransferReverts() public {
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Silver);

        uint256 tokenId = 0;
        vm.prank(alice);
        vm.expectRevert(MembershipNFT.MembershipNFT__Soulbound.selector);
        nft.transferFrom(alice, bob, tokenId);
    }

    function test_NFT_OnlyOwnerCanMint() public {
        vm.prank(alice);
        vm.expectRevert();
        nft.mint(alice, MembershipNFT.Tier.Bronze);
    }

    //Mock Price Feed tests
    function test_PriceFeed_LatestRoundData() public view {
        (, int256 price,,,) = priceFeed.latestRoundData();
        assertEq(price, ETH_PRICE);
        assertEq(priceFeed.decimals(), 8);
    }

    function test_PriceFeed_SetPrice() public {
        vm.prank(admin);
        priceFeed.setPrice(3_000 * 1e8);

        (, int256 price,,,) = priceFeed.latestRoundData();
        assertEq(price, 3_000 * 1e8);
    }

    function test_PriceFeed_InvalidPrice() public {
        vm.prank(admin);
        vm.expectRevert(MockPriceFeed.MockPriceFeed__InvalidPrice.selector);
        priceFeed.setPrice(0);
    }

    function test_PriceFeed_OnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        priceFeed.setPrice(1 * 1e8);
    }

    //Staking Test
    function test_Stake_Success() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 10 ether, LockVault.LockTier.ThirtyDays);

        LockVault.Stake[] memory stakes = vault.getUserStakes(alice);
        assertEq(stakes.length, 1);
        assertEq(stakes[0].amount, 10 ether);
        assertFalse(stakes[0].claimed);
    }

    function test_Stake_ZeroAmountReverts() public {
        vm.prank(alice);
        vm.expectRevert(LockVault.LockVault__ZeroAmount.selector);
        vault.stake(address(stakingToken), 0, LockVault.LockTier.ThirtyDays);
    }

    function test_Stake_NotWhitelistedReverts() public {
        MockERC20 rand = new MockERC20("Rand", "RND");
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(LockVault.LockVault__TokenNotWhitelisted.selector, address(rand)));
        vault.stake(address(rand), 1 ether, LockVault.LockTier.ThirtyDays);
    }

    function test_Stake_MultipleStakes() public {
        vm.startPrank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);
        vault.stake(address(stakingToken), 2 ether, LockVault.LockTier.NinetyDays);
        vault.stake(address(stakingToken), 3 ether, LockVault.LockTier.OneEightyDays);
        vm.stopPrank();

        assertEq(vault.getUserStakes(alice).length, 3);
    }

    //Withdraw tests
    function test_Withdraw_AfterLock() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 10 ether, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + 30 days);

        uint256 tokensBefore = stakingToken.balanceOf(alice);
        uint256 rewardsBefore = vaultToken.balanceOf(alice);

        vm.prank(alice);
        vault.withdraw(0);

        assertEq(stakingToken.balanceOf(alice), tokensBefore + 10 ether, "staked tokens returned");
        assertGt(vaultToken.balanceOf(alice), rewardsBefore, "rewards minted");
    }

    function test_Withdraw_BeforeLockReverts() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 10 ether, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + 29 days);

        vm.prank(alice);
        vm.expectRevert();
        vault.withdraw(0);
    }

    function test_Withdraw_AlreadyClaimedReverts() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 5 ether, LockVault.LockTier.ThirtyDays);
        vm.warp(block.timestamp + 30 days);

        vm.startPrank(alice);
        vault.withdraw(0);
        vm.expectRevert(abi.encodeWithSelector(LockVault.LockVault__StakeAlreadyClaimed.selector, 0));
        vault.withdraw(0);
        vm.stopPrank();
    }

    function test_Withdraw_InvalidIndexReverts() public {
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(LockVault.LockVault__InvalidStakeIndex.selector, 0));
        vault.withdraw(0);
    }

    //Reward Calculation tests
    function test_RewardCalc_ThirtyDays() public {
        uint256 amount = 1 ether;
        vm.prank(alice);
        vault.stake(address(stakingToken), amount, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + 30 days);

        //Expected: amount * BASE_RATE * duration / PRECISION * multiplier(1x)
        uint256 expected = (amount * BASE_RATE * 30 days) / 1e18;
        //multiplier 1x => expected stays same
        //no membership bonus
        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    function test_RewardCalc_NinetyDays() public {
        uint256 amount = 1 ether;
        vm.prank(alice);
        vault.stake(address(stakingToken), amount, LockVault.LockTier.NinetyDays);

        vm.warp(block.timestamp + 90 days);

        //Expected: base * 2.5
        uint256 base = (amount * BASE_RATE * 90 days) / 1e18;
        uint256 expected = (base * 25) / 10;
        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    function test_RewardCalc_OneEightyDays() public {
        uint256 amount = 1 ether;
        vm.prank(alice);
        vault.stake(address(stakingToken), amount, LockVault.LockTier.OneEightyDays);

        vm.warp(block.timestamp + 180 days);

        uint256 base = (amount * BASE_RATE * 180 days) / 1e18;
        uint256 expected = (base * 60) / 10; // 6x
        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    //Emergency Withdraw tests
    function test_EmergencyWithdraw_HalfPenalty() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 10 ether, LockVault.LockTier.ThirtyDays);

        //Warp to halfway
        vm.warp(block.timestamp + 15 days);

        uint256 pending = vault.getPendingRewards(alice, 0);

        uint256 aliceRewardBefore = vaultToken.balanceOf(alice);
        uint256 treasuryBefore = vaultToken.balanceOf(treasury);

        vm.prank(alice);
        vault.emergencyWithdraw(0);

        uint256 aliceGot = vaultToken.balanceOf(alice) - aliceRewardBefore;
        uint256 treasuryGot = vaultToken.balanceOf(treasury) - treasuryBefore;

        assertApproxEqAbs(aliceGot, pending / 2, 1e5, "alice gets half");
        assertApproxEqAbs(treasuryGot, pending / 2, 1e5, "treasury gets half");
        assertEq(stakingToken.balanceOf(alice), 1000 ether, "staked tokens fully returned");
    }

    function test_EmergencyWithdraw_Emits_Event() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 5 ether, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + 10 days);

        vm.prank(alice);
        vm.expectEmit(true, true, false, false);
        emit LockVault.EmergencyWithdrawn(alice, address(stakingToken), 5 ether, 0, 0, 0);
        vault.emergencyWithdraw(0);
    }

    function test_EmergencyWithdraw_RevertsAfterLockExpiry() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 5 ether, LockVault.LockTier.ThirtyDays);

        // Warp past the full lock duration
        vm.warp(block.timestamp + 30 days);

        // Should revert as lock has expired, must use withdraw() instead
        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(
                LockVault.LockVault__StakeNotExpired.selector,
                block.timestamp // unlockTime == current time at exactly 30 days
            )
        );
        vault.emergencyWithdraw(0);
    }

    //Membership bonus test
    function test_MembershipBonus_Bronze() public {
        //No membership first
        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);

        //Mint Bronze membership mid-stake
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Bronze);

        vm.warp(block.timestamp + 30 days);

        uint256 base = (1 ether * BASE_RATE * 30 days) / 1e18; //1x lock multiplier
        uint256 expected = base + (base * 10) / 100; //+10% Bronze

        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    function test_MembershipBonus_Silver() public {
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Silver);

        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);
        vm.warp(block.timestamp + 30 days);

        uint256 base = (1 ether * BASE_RATE * 30 days) / 1e18;
        uint256 expected = base + (base * 25) / 100;
        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    function test_MembershipBonus_Gold() public {
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Gold);

        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);
        vm.warp(block.timestamp + 30 days);

        uint256 base = (1 ether * BASE_RATE * 30 days) / 1e18;
        uint256 expected = base + (base * 50) / 100;
        assertApproxEqAbs(vault.getPendingRewards(alice, 0), expected, 1e5);
    }

    function test_MembershipBonus_AppliedAtClaim_NotDeposit() public {
        //Stake without membership
        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);

        //Get membership after staking
        vm.prank(admin);
        nft.mint(alice, MembershipNFT.Tier.Gold);

        vm.warp(block.timestamp + 30 days);

        //Should still get Gold bonus
        uint256 pending = vault.getPendingRewards(alice, 0);
        uint256 base = (1 ether * BASE_RATE * 30 days) / 1e18;
        uint256 expectedWithBonus = base + (base * 50) / 100;
        assertApproxEqAbs(pending, expectedWithBonus, 1e5);
    }

    //Access Control test
    function test_AccessControl_WhitelistTokenOnlyOwner() public {
        MockERC20 rand = new MockERC20("R", "R");
        vm.prank(alice);
        vm.expectRevert();
        vault.whitelistToken(address(rand), address(priceFeed));
    }

    function test_AccessControl_DelistTokenOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        vault.delistToken(address(stakingToken));
    }

    function test_AccessControl_SetRewardRateOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        vault.setBaseRewardRate(1e10);
    }

    function test_AccessControl_SetTreasuryOnlyOwner() public {
        vm.prank(alice);
        vm.expectRevert();
        vault.setTreasury(alice);
    }

    //Whitelist Test
    function test_Whitelist_AddToken() public {
        MockERC20 newToken = new MockERC20("New", "NEW");
        MockPriceFeed newFeed = new MockPriceFeed(admin, 1 * 1e8, "NEW / USD");

        vm.prank(admin);
        vault.whitelistToken(address(newToken), address(newFeed));
        //No revert = success, can now stake with it
    }

    function test_Whitelist_AlreadyWhitelisted() public {
        vm.prank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(LockVault.LockVault__TokenAlreadyWhitelisted.selector, address(stakingToken))
        );
        vault.whitelistToken(address(stakingToken), address(priceFeed));
    }

    function test_Delist_PreventsNewStakes() public {
        vm.prank(admin);
        vault.delistToken(address(stakingToken));

        vm.prank(alice);
        vm.expectRevert(
            abi.encodeWithSelector(LockVault.LockVault__TokenNotWhitelisted.selector, address(stakingToken))
        );
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);
    }

    function test_Delist_ExistingStakesCanStillWithdraw() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 5 ether, LockVault.LockTier.ThirtyDays);

        vm.prank(admin);
        vault.delistToken(address(stakingToken));

        vm.warp(block.timestamp + 30 days);

        //Should still be able to withdraw
        vm.prank(alice);
        vault.withdraw(0);
        assertEq(stakingToken.balanceOf(alice), 1000 ether);
    }

    //Total locked value test (TVL)
    function test_TVL_CorrectValue() public {
        vm.prank(alice);
        vault.stake(address(stakingToken), 1 ether, LockVault.LockTier.ThirtyDays);

        //1 ether at $2000 with 8 decimals oracle
        uint256 tvl = vault.getTotalValueLocked();
        assertEq(tvl, uint256(ETH_PRICE));
    }

    function test_TVL_ZeroWhenEmpty() public view {
        assertEq(vault.getTotalValueLocked(), 0);
    }

    //Fuzz test
    function testFuzz_RewardMath_ThirtyDays(uint256 amount, uint256 elapsedSec) public {
        amount = bound(amount, 1e6, 100 ether); //avoid dust and overflow
        elapsedSec = bound(elapsedSec, 0, 30 days);

        stakingToken.mint(alice, amount);
        vm.prank(alice);
        stakingToken.approve(address(vault), amount);

        vm.prank(alice);
        vault.stake(address(stakingToken), amount, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + elapsedSec);

        uint256 pending = vault.getPendingRewards(alice, 0);

        //Reward must be non-negative and scale linearly with amount and time
        //At max elapsed it should equal full lock reward
        uint256 maxReward = (amount * BASE_RATE * 30 days) / 1e18;
        assertLe(pending, maxReward + 1, "pending should not exceed full lock reward");

        if (elapsedSec == 30 days) {
            assertApproxEqAbs(pending, maxReward, 1e5, "at expiry should equal max");
        }
    }

    function testFuzz_EmergencyWithdraw_PenaltyInvariant(uint256 amount, uint256 elapsedSec) public {
        amount = bound(amount, 1e6, 100 ether);
        elapsedSec = bound(elapsedSec, 1, 29 days);

        stakingToken.mint(alice, amount);
        vm.prank(alice);
        stakingToken.approve(address(vault), amount);

        vm.prank(alice);
        vault.stake(address(stakingToken), amount, LockVault.LockTier.ThirtyDays);

        vm.warp(block.timestamp + elapsedSec);

        uint256 pending = vault.getPendingRewards(alice, 0);
        uint256 rewardBefore = vaultToken.balanceOf(alice);
        uint256 treasuryBefore = vaultToken.balanceOf(treasury);

        vm.prank(alice);
        vault.emergencyWithdraw(0);

        uint256 aliceGot = vaultToken.balanceOf(alice) - rewardBefore;
        uint256 treasuryGot = vaultToken.balanceOf(treasury) - treasuryBefore;

        //alice + treasury should sum to pending (within rounding)
        assertApproxEqAbs(aliceGot + treasuryGot, pending, 2, "sum invariant");
        //alice should get roughly half
        assertApproxEqAbs(aliceGot, pending / 2, 2, "alice half invariant");
    }
}
