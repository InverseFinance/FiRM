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

/// @notice Ethereum CL50 execution for a single DBR swap helper.
contract AeroDbrSwapExecutor is IDbrSwap {
    using SafeERC20 for IERC20;

    error WrongPool();
    error UnauthorizedCaller();
    error IncompleteSwap();

    address public constant DOLA = 0x865377367054516e17014CcdED1e7d814EDC9ce4;
    address public constant DBR = 0xAD038Eb671c44b853887A7E32528FaB35dC5D710;
    address public constant POOL = 0x602462247fF487FBf3E091f98D505F73a205e3A0;
    int24 public constant TICK_SPACING = 50;
    ISlipstreamRouter public constant ROUTER = ISlipstreamRouter(0x9Ee35Bf1bd69a03c6F0393582030fCe8Bb93D418);

    // Stored so the deployment script can verify the same runtime code for each helper.
    address public override caller;

    constructor(address _caller) {
        if (_caller.code.length == 0) revert UnauthorizedCaller();
        ISlipstreamFactory factory = ISlipstreamFactory(ROUTER.factory());
        if (factory.getPool(DOLA, DBR, TICK_SPACING) != POOL) revert WrongPool();
        caller = _caller;
    }

    function buyDbr(uint256 dolaIn, uint256 minDbrOut, address receiver) external override returns (uint256) {
        return _swap(DOLA, DBR, dolaIn, minDbrOut, receiver);
    }

    function sellDbr(uint256 dbrIn, uint256 minDolaOut, address receiver) external override returns (uint256) {
        return _swap(DBR, DOLA, dbrIn, minDolaOut, receiver);
    }

    function _swap(address tokenIn, address tokenOut, uint256 amountIn, uint256 minOut, address receiver)
        private
        returns (uint256 amountOut)
    {
        if (msg.sender != caller) revert UnauthorizedCaller();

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
