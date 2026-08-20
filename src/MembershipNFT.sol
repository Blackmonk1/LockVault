// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title MembershipNFT
/// @notice Soulbound (non-transferable) membership NFT with Bronze / Silver / Gold tiers.
/// @dev    Minting is owner-only (see trust model in README). Transfers are blocked via
///         _update override; minting is permitted because `from == address(0)`.
contract MembershipNFT is ERC721, Ownable {
    error MembershipNFT__Soulbound();
    error MembershipNFT__AlreadyHasMembership(address user);
    error MembershipNFT__NoMembership(address user);
    error MembershipNFT__ZeroAddress();

    enum Tier {
        Bronze,
        Silver,
        Gold
    }

    struct MemberInfo {
        Tier tier;
        uint96 tokenId; // packed into the same slot
    }

    uint256 private _nextTokenId;

    /// @notice Maps token ID to member info
    mapping(uint256 => MemberInfo) private _memberInfo;

    /// @notice Tracks which token ID each address holds;

    mapping(address => uint256) private _holderToken;
    mapping(address => bool) private _hasMembership;

    event MembershipMinted(address indexed to, uint256 indexed tokenId, Tier tier);

    constructor(address initialOwner) ERC721("LockVault Membership", "LVM") Ownable(initialOwner) {}

    /// @notice Mint a membership NFT to  Owner-only.
    /// @dev Each address may hold at most one membership NFT.
    function mint(address to, Tier tier) external onlyOwner {
        if (to == address(0)) revert MembershipNFT__ZeroAddress();
        if (_hasMembership[to]) revert MembershipNFT__AlreadyHasMembership(to);

        uint256 tokenId = _nextTokenId++;
        _memberInfo[tokenId] = MemberInfo({tier: tier, tokenId: uint96(tokenId)});
        _holderToken[to] = tokenId;
        _hasMembership[to] = true;

        _mint(to, tokenId);
        emit MembershipMinted(to, tokenId, tier);
    }

    /// @notice Returns the membership tier of user. Reverts if they have no membership.
    function getTier(address user) external view returns (Tier) {
        if (!_hasMembership[user]) revert MembershipNFT__NoMembership(user);
        uint256 tokenId = _holderToken[user];
        return _memberInfo[tokenId].tier;
    }

    /// @notice Returns true if user holds a membership NFT.
    function hasMembership(address user) external view returns (bool) {
        return _hasMembership[user];
    }

    /// @dev Override _update to block all transfers except mints (from == address(0)).
    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);

        // Allow minting (from == address(0))
        if (from != address(0)) {
            revert MembershipNFT__Soulbound();
        }
    }
}
