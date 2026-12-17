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

    constructor(address _gov) Ownable(_gov) {}

    function setDbrSwap(IDbrSwap swap) external onlyGov {
        if (address(swap).code.length == 0 || address(swap) == address(this)) revert InvalidDbrSwap();
        emit NewDbrSwap(address(dbrSwap), address(swap));
        dbrSwap = swap;
    }

    function _buyDbr(uint256 amount, uint256 minOut, address receiver) internal override {
        _swap(IERC20(address(DOLA)), amount, minOut, receiver);
    }

    function _sellDbr(uint256 amount, uint256 minOut, address receiver) internal override {
        _swap(IERC20(address(DBR)), amount, minOut, receiver);
    }

    function _swap(IERC20 inputToken, uint256 amount, uint256 minOut, address receiver) private {
        if (amount == 0 && minOut == 0) return;
        IDbrSwap swap = dbrSwap;
        if (amount == 0 || minOut == 0 || receiver == address(0) || receiver == address(swap)) {
            revert InvalidDbrOrder();
        }
        if (address(swap) == address(0)) revert InvalidDbrSwap();

        bool buyingDbr = address(inputToken) == address(DOLA);
        uint256 remaining = inputToken.balanceOf(address(this)) - amount;
        // DBR.balanceOf floors a deficit at zero, even when the transfer paid down part of it.
        uint256 beforeOut = buyingDbr ? IDbrBalances(address(DBR)).balances(receiver) : DOLA.balanceOf(receiver);
        inputToken.forceApprove(address(swap), amount);
        uint256 received = buyingDbr ? swap.buyDbr(amount, minOut, receiver) : swap.sellDbr(amount, minOut, receiver);
        uint256 afterOut = buyingDbr ? IDbrBalances(address(DBR)).balances(receiver) : DOLA.balanceOf(receiver);
        if (
            inputToken.balanceOf(address(this)) != remaining || inputToken.allowance(address(this), address(swap)) != 0
                || received < minOut || afterOut != beforeOut + received
        ) revert IncompleteDbrSwap();
    }
}
