// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @title VaultToken
/// @notice Protocol reward token with a hard cap and restricted minting
contract VaultToken is ERC20, Ownable {
    error VaultToken__SupplyCapExceeded(uint256 requested, uint256 available);
    error VaultToken__OnlyVault();
    error VaultToken__ZeroAddress();

    uint256 public constant MAX_SUPPLY = 10_000_000 * 1e18;

    /// @notice The address of the LockVault contract — the sole authorized minter
    address public vault;

    event VaultSet(address indexed vault);

    constructor(address initialOwner) ERC20("VaultToken", "VLT") Ownable(initialOwner) {}

    /// @notice Set (or update) the authorized minter. Owner-only.
    /// @dev    Called once by the deployment script right after LockVault is deployed.
    function setVault(address newVault) external onlyOwner {
        if (newVault == address(0)) revert VaultToken__ZeroAddress();
        vault = newVault;
        emit VaultSet(newVault);
    }

    /// @notice Mint reward tokens. Only the LockVault contract may call this.
    function mint(address to, uint256 amount) external {
        if (msg.sender != vault) revert VaultToken__OnlyVault();

        uint256 available = MAX_SUPPLY - totalSupply();
        if (amount > available) {
            revert VaultToken__SupplyCapExceeded(amount, available);
        }

        _mint(to, amount);
    }
}
