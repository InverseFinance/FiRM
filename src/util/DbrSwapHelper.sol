// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {OffchainAbstractHelper} from "src/util/OffchainAbstractHelper.sol";
import {Ownable} from "src/util/Ownable.sol";
import {IERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";

interface IDbrBalances {
    function balances(address account) external view returns (uint256);
}

abstract contract DbrSwapHelper is Ownable, OffchainAbstractHelper {
    using SafeERC20 for IERC20;

    IDbrSwap public dbrSwap;

    event NewDbrSwap(address indexed oldSwap, address indexed newSwap);

    error InvalidDbrSwap();
    error InvalidDbrOrder();
    error IncompleteDbrSwap();
    error UseExternalQuote();

    constructor(address _gov) Ownable(_gov) {}

    function setDbrSwap(IDbrSwap swap) external onlyGov {
        if (address(swap).code.length == 0 || address(swap) == address(this)) revert InvalidDbrSwap();
        emit NewDbrSwap(address(dbrSwap), address(swap));
        dbrSwap = swap;
    }

    /// @dev Size the purchase off-chain against the active route, including the cost in the debt.
    function approximateDolaAndDbrNeeded(uint256, uint256, uint256)
        public
        view
        virtual
        override
        returns (uint256, uint256)
    {
        revert UseExternalQuote();
    }

    function _buyDbr(uint256 amount, uint256 minOut, address receiver) internal override {
        _swap(true, amount, minOut, receiver);
    }

    function _sellDbr(uint256 amount, uint256 minOut, address receiver) internal override {
        _swap(false, amount, minOut, receiver);
    }

    function _swap(bool buying, uint256 amount, uint256 minOut, address receiver) private {
        if (amount == 0 && minOut == 0) return;
        IDbrSwap swap = dbrSwap;
        if (amount == 0 || minOut == 0 || receiver == address(0) || receiver == address(swap)) {
            revert InvalidDbrOrder();
        }
        if (address(swap) == address(0)) revert InvalidDbrSwap();

        IERC20 input = IERC20(buying ? address(DOLA) : address(DBR));
        uint256 remaining = input.balanceOf(address(this)) - amount;
        uint256 beforeOut = _outputBalance(buying, receiver);
        input.forceApprove(address(swap), amount);
        uint256 received = buying ? swap.buyDbr(amount, minOut, receiver) : swap.sellDbr(amount, minOut, receiver);
        if (
            input.balanceOf(address(this)) != remaining || input.allowance(address(this), address(swap)) != 0
                || received < minOut || _outputBalance(buying, receiver) != beforeOut + received
        ) revert IncompleteDbrSwap();
    }

    function _outputBalance(bool buying, address receiver) private view returns (uint256) {
        // DBR.balanceOf floors a deficit at zero, even when the transfer paid down part of it.
        return buying ? IDbrBalances(address(DBR)).balances(receiver) : DOLA.balanceOf(receiver);
    }
}
