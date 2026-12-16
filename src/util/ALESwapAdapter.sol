// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {AeroDbrSwap} from "src/util/AeroDbrSwap.sol";

/// @notice Curve-compatible exchange for ALE v5's DBR purchases and sales.
/// @dev Activate with setCurvePool(adapter, 0, 1). Clients must size buys using Aero quotes
///      on the full debt before signing. The legacy get_dy-based estimator is unsupported.
contract ALESwapAdapter is AeroDbrSwap {
    address public constant ALE = 0x43Fa5E63253b00D5e34f42e711D734A058142055;

    function exchange(uint256 i, uint256 j, uint256 amountIn, uint256 minOut, address receiver)
        external
        returns (uint256)
    {
        if (msg.sender != ALE) revert UnauthorizedCaller();
        if (i == 0 && j == 1) return _swap(DOLA, DBR, amountIn, minOut, receiver);
        if (i == 1 && j == 0) return _swap(DBR, DOLA, amountIn, minOut, receiver);
        revert UnsupportedPair();
    }
}
