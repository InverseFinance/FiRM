// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {ALE} from "src/util/ALE.sol";
import {CurveHelper} from "src/util/CurveHelper.sol";

/// @dev Historical market forks seed TriDBR and use its view estimator.
contract CurveTestALE is ALE {
    constructor(address pool, address gov_) ALE(gov_) {
        dbrSwap = new CurveTestSwap(pool);
    }

    function approximateDolaAndDbrNeeded(uint256 borrow, uint256 period, uint256 iterations)
        public
        view
        override
        returns (uint256, uint256)
    {
        return CurveTestSwap(payable(address(dbrSwap))).approximateDolaAndDbrNeeded(borrow, period, iterations);
    }
}

contract CurveTestSwap is CurveHelper, IDbrSwap {
    address public immutable override caller;

    constructor(address pool) CurveHelper(pool, msg.sender) {
        caller = msg.sender;
    }

    function buyDbr(uint256 amount, uint256 minOut, address receiver) external override returns (uint256) {
        require(msg.sender == caller);
        DOLA.transferFrom(msg.sender, address(this), amount);
        DOLA.approve(address(curvePool), amount);
        return curvePool.exchange(dolaIndex, dbrIndex, amount, minOut, receiver);
    }

    function sellDbr(uint256 amount, uint256 minOut, address receiver) external override returns (uint256) {
        require(msg.sender == caller);
        DBR.transferFrom(msg.sender, address(this), amount);
        DBR.approve(address(curvePool), amount);
        return curvePool.exchange(dbrIndex, dolaIndex, amount, minOut, receiver);
    }
}
