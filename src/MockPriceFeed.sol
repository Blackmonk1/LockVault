// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/// @notice Minimal Chainlink AggregatorV3Interface
interface AggregatorV3Interface {
    function decimals() external view returns (uint8);
    function description() external view returns (string memory);
    function version() external view returns (uint256);

    function latestRoundData()
        external
        view
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

/// @title MockPriceFeed
/// @notice Owner-updatable mock oracle that mirrors Chainlink's AggregatorV3Interface.
contract MockPriceFeed is AggregatorV3Interface, Ownable {
    error MockPriceFeed__InvalidPrice();

    uint8 private constant _DECIMALS = 8; // matches Chainlink USD feeds
    string private _description;
    uint80 private _roundId;
    int256 private _price;

    event PriceUpdated(int256 newPrice, uint80 roundId);

    constructor(address initialOwner, int256 initialPrice, string memory desc) Ownable(initialOwner) {
        if (initialPrice <= 0) revert MockPriceFeed__InvalidPrice();
        _price = initialPrice;
        _description = desc;
        _roundId = 1;
    }

    /// @notice Manually update the price. Owner-only.
    function setPrice(int256 newPrice) external onlyOwner {
        if (newPrice <= 0) revert MockPriceFeed__InvalidPrice();
        _roundId++;
        _price = newPrice;
        emit PriceUpdated(newPrice, _roundId);
    }

    function decimals() external pure override returns (uint8) {
        return _DECIMALS;
    }

    function description() external view override returns (string memory) {
        return _description;
    }

    function version() external pure override returns (uint256) {
        return 1;
    }

    function latestRoundData()
        external
        view
        override
        returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        return (_roundId, _price, block.timestamp, block.timestamp, _roundId);
    }
}
