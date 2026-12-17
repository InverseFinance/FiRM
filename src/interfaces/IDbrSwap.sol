// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

/// @notice An exact-input DOLA/DBR route. Pull only from the caller and pay the receiver directly.
interface IDbrSwap {
    function buyDbr(uint256 dolaIn, uint256 minDbrOut, address receiver) external returns (uint256 dbrOut);
    function sellDbr(uint256 dbrIn, uint256 minDolaOut, address receiver) external returns (uint256 dolaOut);
}
