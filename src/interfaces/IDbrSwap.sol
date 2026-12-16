// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

/// @notice An exact-input DOLA/DBR route. Pull the input from the authorized helper
///         and pay the output directly to the requested receiver.
interface IDbrSwap {
    function caller() external view returns (address);
    function buyDbr(uint256 dolaIn, uint256 minDbrOut, address receiver) external returns (uint256 dbrOut);
    function sellDbr(uint256 dbrIn, uint256 minDolaOut, address receiver) external returns (uint256 dolaOut);
}
