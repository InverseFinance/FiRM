// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {AeroDbrSwap} from "src/util/AeroDbrSwap.sol";

/// @notice Ethereum CL50 execution for a single DBR swap helper.
contract AeroDbrSwapExecutor is IDbrSwap, AeroDbrSwap {
    error UnauthorizedCaller();

    // Stored so the deployment script can verify the same runtime code for each helper.
    address public override caller;

    constructor(address _caller) {
        if (_caller.code.length == 0) revert UnauthorizedCaller();
        caller = _caller;
    }

    function buyDbr(uint256 dolaIn, uint256 minDbrOut, address receiver) external override returns (uint256) {
        if (msg.sender != caller) revert UnauthorizedCaller();
        return _swap(DOLA, DBR, dolaIn, minDbrOut, receiver);
    }

    function sellDbr(uint256 dbrIn, uint256 minDolaOut, address receiver) external override returns (uint256) {
        if (msg.sender != caller) revert UnauthorizedCaller();
        return _swap(DBR, DOLA, dbrIn, minDolaOut, receiver);
    }
}
