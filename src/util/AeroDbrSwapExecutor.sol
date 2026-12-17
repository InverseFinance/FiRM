// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {IERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/utils/SafeERC20.sol";

interface ISlipstreamRouter {
    struct ExactInputSingleParams {
        address tokenIn;
        address tokenOut;
        int24 tickSpacing;
        address recipient;
        uint256 deadline;
        uint256 amountIn;
        uint256 amountOutMinimum;
        uint160 sqrtPriceLimitX96;
    }

    function factory() external view returns (address);
    function exactInputSingle(ExactInputSingleParams calldata params) external payable returns (uint256);
}

interface ISlipstreamFactory {
    function getPool(address tokenA, address tokenB, int24 tickSpacing) external view returns (address);
}

/// @notice Exact-input DBR swaps through the Ethereum Aero DOLA/DBR CL50 pool.
contract AeroDbrSwapExecutor is IDbrSwap {
    using SafeERC20 for IERC20;

    error UnauthorizedCaller();
    error UnsupportedPair();
    error InvalidReceiver();
    error InvalidAmount();
    error WrongPool();
    error IncompleteSwap();

    address public constant DOLA = 0x865377367054516e17014CcdED1e7d814EDC9ce4;
    address public constant DBR = 0xAD038Eb671c44b853887A7E32528FaB35dC5D710;
    address public constant INV = 0x41D5D79431A913C4aE7d69a668ecdfE5fF9DFB68;
    address public constant REWARDS_HELPER = 0x3363Ad5780316Fd5180Bb9F34297B533fb9cB335;
    address public constant POOL = 0x602462247fF487FBf3E091f98D505F73a205e3A0;
    int24 public constant TICK_SPACING = 50;
    ISlipstreamRouter public constant ROUTER = ISlipstreamRouter(0x9Ee35Bf1bd69a03c6F0393582030fCe8Bb93D418);

    constructor() {
        ISlipstreamFactory factory = ISlipstreamFactory(ROUTER.factory());
        if (factory.getPool(DOLA, DBR, TICK_SPACING) != POOL) revert WrongPool();
    }

    function buyDbr(uint256 dolaIn, uint256 minDbrOut, address receiver) external override returns (uint256) {
        return _swap(DOLA, DBR, dolaIn, minDbrOut, receiver);
    }

    function sellDbr(uint256 dbrIn, uint256 minDolaOut, address receiver) external override returns (uint256) {
        return _swap(DBR, DOLA, dbrIn, minDolaOut, receiver);
    }

    /// @dev DbrHelper checks all three coins during setup, even when INV sales are disabled.
    function coins(uint256 index) external pure returns (address) {
        if (index == 0) return DOLA;
        if (index == 1) return DBR;
        if (index == 2) return INV;
        revert UnsupportedPair();
    }

    /// @notice Curve-compatible DBR sale for the existing Rewards Helper.
    function exchange(uint256 i, uint256 j, uint256 amountIn, uint256 minOut, address receiver)
        external
        returns (uint256)
    {
        if (msg.sender != REWARDS_HELPER) revert UnauthorizedCaller();
        if (i != 1 || j != 0) revert UnsupportedPair();
        return _swap(DBR, DOLA, amountIn, minOut, receiver);
    }

    /// @dev Always charge the caller, including when the receiver is a different account.
    function _swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address receiver)
        internal
        returns (uint256 amountOut)
    {
        if (amountIn == 0 || minOut == 0) revert InvalidAmount();
        if (receiver == address(0) || receiver == address(this)) revert InvalidReceiver();
        IERC20 input = IERC20(tokenIn);
        uint256 balanceBefore = input.balanceOf(address(this));
        input.safeTransferFrom(msg.sender, address(this), amountIn);
        input.forceApprove(address(ROUTER), amountIn);
        amountOut = ROUTER.exactInputSingle(
            ISlipstreamRouter.ExactInputSingleParams({
                tokenIn: tokenIn,
                tokenOut: tokenOut,
                tickSpacing: TICK_SPACING,
                recipient: receiver,
                deadline: block.timestamp,
                amountIn: amountIn,
                amountOutMinimum: minOut,
                sqrtPriceLimitX96: 0
            })
        );

        // Slipstream can reach the price limit before consuming all input, even if minOut was met.
        if (input.balanceOf(address(this)) != balanceBefore) revert IncompleteSwap();
    }
}
