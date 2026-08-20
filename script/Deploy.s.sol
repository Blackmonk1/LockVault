// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {VaultToken} from "../src/VaultToken.sol";
import {MembershipNFT} from "../src/MembershipNFT.sol";
import {MockPriceFeed} from "../src/MockPriceFeed.sol";
import {MockERC20} from "../src/MockERC20.sol";
import {LockVault} from "../src/LockVault.sol";

contract Deploy is Script {
    //1 reward token per second per 1e18 staked tokens (effectively 1 token per token per second)
    uint256 constant BASE_REWARD_RATE = 1e9;

    //Mock ETH price: $3,000 with 8 decimals
    int256 constant ETH_PRICE = 3_000 * 1e8;

    function run() external {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);

        vm.startBroadcast(deployerKey);

        //Deploy VaultToken (owner = deployer initially, vault will be set after)
        VaultToken vaultToken = new VaultToken(deployer);
        console2.log("VaultToken:", address(vaultToken));

        //Deploy MembershipNFT
        MembershipNFT membershipNFT = new MembershipNFT(deployer);
        console2.log("MembershipNFT:", address(membershipNFT));

        //Deploy MockERC20 staking token
        MockERC20 stakingToken = new MockERC20("Mock WETH", "mWETH");
        console2.log("MockERC20 (mWETH):", address(stakingToken));

        //Deploy price feed for mWETH
        MockPriceFeed priceFeed = new MockPriceFeed(deployer, ETH_PRICE, "mWETH / USD");
        console2.log("MockPriceFeed:", address(priceFeed));

        //Deploy LockVault (treasury = deployer for now)
        LockVault vault = new LockVault(
            deployer,
            address(vaultToken),
            address(membershipNFT),
            deployer, //treasury
            BASE_REWARD_RATE
        );
        console2.log("LockVault:", address(vault));

        //Set vault as authorized minter
        vaultToken.setVault(address(vault));
        console2.log("VaultToken minter set to LockVault");

        //Whitelist staking token in vault
        vault.whitelistToken(address(stakingToken), address(priceFeed));
        console2.log("mWETH whitelisted in LockVault");

        vm.stopBroadcast();
    }
}
