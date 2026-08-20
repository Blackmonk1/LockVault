// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {VaultToken} from "./VaultToken.sol";
import {MembershipNFT} from "./MembershipNFT.sol";
import {AggregatorV3Interface} from "./MockPriceFeed.sol";

/// @title LockVault
/// @notice Time-locked multi-asset staking protocol with membership reward bonuses.
contract LockVault is Ownable {
    using SafeERC20 for IERC20;

    error LockVault__TokenNotWhitelisted(address token);
    error LockVault__ZeroAmount();
    error LockVault__ZeroAddress();
    error LockVault__StakeNotExpired(uint256 unlockTime);
    error LockVault__StakeAlreadyClaimed(uint256 stakeIndex);
    error LockVault__InvalidStakeIndex(uint256 stakeIndex);
    error LockVault__TokenAlreadyWhitelisted(address token);
    error LockVault__RewardCapReached();

    enum LockTier {
        ThirtyDays, // 30 days — 1x
        NinetyDays, // 90 days — 2.5x (represented as 25 / 10)
        OneEightyDays // 180 days — 6x
    }

    struct Stake {
        address token;
        uint256 amount;
        LockTier lockTier;
        uint256 startTimestamp;
        bool claimed;
    }

    struct TokenInfo {
        bool whitelisted;
        address priceFeed; // AggregatorV3Interface
    }

    uint256 public constant PRECISION = 1e18;

    //Lock durations in seconds
    uint256 public constant THIRTY_DAYS = 30 days;
    uint256 public constant NINETY_DAYS = 90 days;
    uint256 public constant ONE_EIGHTY_DAYS = 180 days;

    //Multipliers scaled by 10 to avoid fractions (e.g. 2.5x => 25)
    uint256 private constant MULT_30 = 10; // 1.0x
    uint256 private constant MULT_90 = 25; // 2.5x
    uint256 private constant MULT_180 = 60; // 6.0x
    uint256 private constant MULT_DENOM = 10;

    //Membership bonus numerators (denominator = 100)
    uint256 private constant BONUS_BRONZE = 10;
    uint256 private constant BONUS_SILVER = 25;
    uint256 private constant BONUS_GOLD = 50;

    VaultToken public immutable rewardToken;
    MembershipNFT public immutable membershipNFT;

    address public treasury;

    /// @notice Base reward rate: reward tokens per second per staked token (scaled by PRECISION)
    uint256 public baseRewardRate;

    mapping(address => TokenInfo) private _tokenInfo;
    address[] private _whitelistedTokens; // for TVL enumeration

    /// @notice user => array of stakes
    mapping(address => Stake[]) private _stakes;

    event Staked(address indexed user, address indexed token, uint256 amount, LockTier lockTier, uint256 stakeIndex);
    event Withdrawn(address indexed user, address indexed token, uint256 amount, uint256 reward, uint256 stakeIndex);
    event EmergencyWithdrawn(
        address indexed user,
        address indexed token,
        uint256 amount,
        uint256 rewardPaid,
        uint256 penaltyToTreasury,
        uint256 stakeIndex
    );
    event RewardsClaimed(address indexed user, uint256 amount, uint256 stakeIndex);
    event TokenWhitelisted(address indexed token, address indexed priceFeed);
    event TokenDelisted(address indexed token);
    event RewardRateUpdated(uint256 oldRate, uint256 newRate);
    event TreasuryUpdated(address indexed newTreasury);

    constructor(
        address initialOwner,
        address _rewardToken,
        address _membershipNFT,
        address _treasury,
        uint256 _baseRewardRate
    ) Ownable(initialOwner) {
        if (_rewardToken == address(0) || _membershipNFT == address(0) || _treasury == address(0)) {
            revert LockVault__ZeroAddress();
        }
        rewardToken = VaultToken(_rewardToken);
        membershipNFT = MembershipNFT(_membershipNFT);
        treasury = _treasury;
        baseRewardRate = _baseRewardRate;
    }

    //Admin functions
    function whitelistToken(address token, address priceFeed) external onlyOwner {
        if (token == address(0) || priceFeed == address(0)) revert LockVault__ZeroAddress();
        if (_tokenInfo[token].whitelisted) revert LockVault__TokenAlreadyWhitelisted(token);

        _tokenInfo[token] = TokenInfo({whitelisted: true, priceFeed: priceFeed});
        _whitelistedTokens.push(token);

        emit TokenWhitelisted(token, priceFeed);
    }

    function delistToken(address token) external onlyOwner {
        if (!_tokenInfo[token].whitelisted) revert LockVault__TokenNotWhitelisted(token);
        _tokenInfo[token].whitelisted = false;

        //Swap-and-pop — O(1) removal, loop runs at most once
        uint256 len = _whitelistedTokens.length;
        for (uint256 i; i < len; ++i) {
            if (_whitelistedTokens[i] == token) {
                _whitelistedTokens[i] = _whitelistedTokens[len - 1];
                _whitelistedTokens.pop();
                break;
            }
        }

        emit TokenDelisted(token);
    }

    function setBaseRewardRate(uint256 newRate) external onlyOwner {
        emit RewardRateUpdated(baseRewardRate, newRate);
        baseRewardRate = newRate;
    }

    function setTreasury(address newTreasury) external onlyOwner {
        if (newTreasury == address(0)) revert LockVault__ZeroAddress();
        treasury = newTreasury;
        emit TreasuryUpdated(newTreasury);
    }

    //Staking
    /// @notice Deposit amount of token and lock for the chosen tier.
    function stake(address token, uint256 amount, LockTier lockTier) external {
        if (!_tokenInfo[token].whitelisted) revert LockVault__TokenNotWhitelisted(token);
        if (amount == 0) revert LockVault__ZeroAmount();

        //Effects
        uint256 stakeIndex = _stakes[msg.sender].length;
        _stakes[msg.sender].push(
            Stake({token: token, amount: amount, lockTier: lockTier, startTimestamp: block.timestamp, claimed: false})
        );

        //Emit before external call — satisfies CEI for events
        emit Staked(msg.sender, token, amount, lockTier, stakeIndex);

        //Interaction
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
    }

    //Withdrawal
    /// @notice Withdraw after lock expires. Receive staked tokens + full rewards.
    function withdraw(uint256 stakeIndex) external {
        Stake storage s = _getStake(msg.sender, stakeIndex);

        uint256 unlockTime = s.startTimestamp + _lockDuration(s.lockTier);
        if (block.timestamp < unlockTime) revert LockVault__StakeNotExpired(unlockTime);

        //Cap elapsed to lock duration for normal withdrawal
        uint256 elapsed = _lockDuration(s.lockTier);
        uint256 reward = _computeReward(s.amount, elapsed, s.lockTier, msg.sender);

        address token = s.token;
        uint256 amount = s.amount;

        //Effects
        s.claimed = true;
        s.amount = 0;

        //Emit before interactions
        emit Withdrawn(msg.sender, token, amount, reward, stakeIndex);
        emit RewardsClaimed(msg.sender, reward, stakeIndex);

        //Interactions
        IERC20(token).safeTransfer(msg.sender, amount);
        _mintReward(msg.sender, reward);
    }

    /// @notice Emergency withdrawal before lock expiry. Forfeits 50% of accrued rewards to treasury.
    function emergencyWithdraw(uint256 stakeIndex) external {
        Stake storage s = _getStake(msg.sender, stakeIndex);

        uint256 unlockTime = s.startTimestamp + _lockDuration(s.lockTier);

        // Block emergency withdrawal if lock has already expired — use withdraw() instead
        if (block.timestamp >= unlockTime) revert LockVault__StakeNotExpired(unlockTime);

        uint256 elapsed = block.timestamp - s.startTimestamp;

        uint256 fullReward = _computeReward(s.amount, elapsed, s.lockTier, msg.sender);
        uint256 penalty = fullReward / 2;
        uint256 rewardPaid = fullReward - penalty;

        address token = s.token;
        uint256 amount = s.amount;

        // Effects
        s.claimed = true;
        s.amount = 0;

        // Emit before interactions
        emit EmergencyWithdrawn(msg.sender, token, amount, rewardPaid, penalty, stakeIndex);
        emit RewardsClaimed(msg.sender, rewardPaid, stakeIndex);

        // Interactions
        IERC20(token).safeTransfer(msg.sender, amount);
        _mintReward(msg.sender, rewardPaid);
        if (penalty > 0) {
            _mintReward(treasury, penalty);
        }
    }

    //View Functions
    function getUserStakes(address user) external view returns (Stake[] memory) {
        return _stakes[user];
    }

    /// @notice Returns pending rewards for a specific stake at the current block.
    function getPendingRewards(address user, uint256 stakeIndex) external view returns (uint256) {
        if (stakeIndex >= _stakes[user].length) revert LockVault__InvalidStakeIndex(stakeIndex);
        Stake storage s = _stakes[user][stakeIndex];
        if (s.claimed) return 0;

        uint256 duration = _lockDuration(s.lockTier);
        uint256 elapsed = block.timestamp - s.startTimestamp;
        if (elapsed > duration) elapsed = duration;

        return _computeReward(s.amount, elapsed, s.lockTier, user);
    }

    /// @notice Returns total USD value of all staked tokens (8 decimal precision from Chainlink).
    function getTotalValueLocked() external view returns (uint256 tvl) {
        uint256 len = _whitelistedTokens.length;
        for (uint256 i; i < len; ++i) {
            address token = _whitelistedTokens[i];
            address feed = _tokenInfo[token].priceFeed;

            uint256 balance = IERC20(token).balanceOf(address(this));
            if (balance == 0) continue;

            (, int256 price,, uint256 updatedAt,) = AggregatorV3Interface(feed).latestRoundData();
            if (price <= 0 || updatedAt == 0) continue;

            //price has 8 decimals, balance has 18 → divide by 1e18 → result in 8-decimal USD
            tvl += (balance * uint256(price)) / PRECISION;
        }
    }

    //Internal helpers
    function _getStake(address user, uint256 stakeIndex) internal view returns (Stake storage) {
        if (stakeIndex >= _stakes[user].length) revert LockVault__InvalidStakeIndex(stakeIndex);
        Stake storage s = _stakes[user][stakeIndex];
        if (s.claimed) revert LockVault__StakeAlreadyClaimed(stakeIndex);
        return s;
    }

    function _lockDuration(LockTier tier) internal pure returns (uint256) {
        if (tier == LockTier.ThirtyDays) return THIRTY_DAYS;
        if (tier == LockTier.NinetyDays) return NINETY_DAYS;
        return ONE_EIGHTY_DAYS;
    }

    function _lockMultiplierScaled(LockTier tier) internal pure returns (uint256) {
        if (tier == LockTier.ThirtyDays) return MULT_30;
        if (tier == LockTier.NinetyDays) return MULT_90;
        return MULT_180;
    }

    /// @dev All multiplications performed before any division to eliminate divide-before-multiply.
    ///      Formula: amount * rate * elapsed * lockMult * (100 + bonusBps) / (PRECISION * MULT_DENOM * 100)
    function _computeReward(uint256 amount, uint256 elapsed, LockTier lockTier, address user)
        internal
        view
        returns (uint256)
    {
        uint256 bonusBps = _membershipBonus(user); // 0, 10, 25, or 50

        uint256 numerator = amount * baseRewardRate * elapsed * _lockMultiplierScaled(lockTier) * (100 + bonusBps);

        return numerator / (PRECISION * MULT_DENOM * 100);
    }

    /// @dev Returns membership bonus percentage (0, 10, 25, or 50).
    function _membershipBonus(address user) internal view returns (uint256) {
        try membershipNFT.hasMembership(user) returns (bool has) {
            if (!has) return 0;
        } catch {
            return 0;
        }

        try membershipNFT.getTier(user) returns (MembershipNFT.Tier tier) {
            if (tier == MembershipNFT.Tier.Bronze) return BONUS_BRONZE;
            if (tier == MembershipNFT.Tier.Silver) return BONUS_SILVER;
            return BONUS_GOLD;
        } catch {
            return 0;
        }
    }

    /// @dev Mint rewards, silently caps at remaining supply so users can always withdraw principal.
    function _mintReward(address to, uint256 amount) internal {
        if (amount == 0) return;
        uint256 available = VaultToken(address(rewardToken)).MAX_SUPPLY() - rewardToken.totalSupply();
        if (available == 0) return;
        if (amount > available) amount = available;
        rewardToken.mint(to, amount);
    }
}
