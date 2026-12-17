// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";
import {AeroDbrSwapExecutor, ISlipstreamFactory} from "src/util/AeroDbrSwapExecutor.sol";

interface IAeroMetaQuoter {
    function quoteExactInputSingleV3(address pool, address tokenIn, uint256 amountIn, uint160 sqrtPriceLimitX96)
        external
        returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed);
}

abstract contract AeroDbrSwapForkBase is Test {
    IERC20 internal constant DOLA = IERC20(0x865377367054516e17014CcdED1e7d814EDC9ce4);
    IERC20 internal constant DBR = IERC20(0xAD038Eb671c44b853887A7E32528FaB35dC5D710);
    IERC20 internal constant INV = IERC20(0x41D5D79431A913C4aE7d69a668ecdfE5fF9DFB68);
    IERC20 internal constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address internal constant WETH_MARKET = 0x63Df5e23Db45a2066508318f172bA45B9CD37035;
    address internal constant TRI_DBR = 0x66da369fC5dBBa0774Da70546Bd20F2B242Cd34d;
    address internal constant POOL = 0x602462247fF487FBf3E091f98D505F73a205e3A0;
    address internal constant GOV = 0x926dF14a23BE491164dCF93f4c468A50ef659D5B;
    address internal constant RECEIVER = address(0xb0b);

    AeroDbrSwapExecutor internal executor;
    address internal caller;
    bytes private curveCode;

    function _forkWithoutTriDbr() internal {
        vm.createSelectFork("mainnet", 26_642_905);
        assertEq(block.chainid, 1);
        _emptyPool(DOLA);
        _emptyPool(DBR);
        _emptyPool(INV);
        // Forbid quotes and execution as well. Only the rollback tests restore the coin getters.
        curveCode = TRI_DBR.code;
        vm.etch(TRI_DBR, hex"60006000fd");
    }

    function _emptyPool(IERC20 token) private {
        uint256 balance = token.balanceOf(TRI_DBR);
        vm.prank(TRI_DBR);
        assertTrue(token.transfer(address(0xdead), balance));
        assertEq(token.balanceOf(TRI_DBR), 0);
    }

    function _restoreCurveCode() internal {
        vm.etch(TRI_DBR, curveCode);
    }

    function _quote(IERC20 input, uint256 amount) internal returns (uint256 out) {
        IAeroMetaQuoter quoter = IAeroMetaQuoter(0x1dDfeC5058180C207F55BB77D95AcDd0d8227868);
        (out,,) = quoter.quoteExactInputSingleV3(POOL, address(input), amount, 0);
        assertGt(out, 0);
    }

    function _assertClean() internal view {
        address router = address(executor.ROUTER());
        assertEq(DBR.balanceOf(address(executor)), 0);
        assertEq(DOLA.balanceOf(address(executor)), 0);
        assertEq(DBR.allowance(address(executor), router), 0);
        assertEq(DOLA.allowance(address(executor), router), 0);
        assertEq(DBR.balanceOf(TRI_DBR), 0);
        assertEq(DOLA.balanceOf(TRI_DBR), 0);
        assertEq(INV.balanceOf(TRI_DBR), 0);
    }

    function testPoolAndIndices() public view {
        assertEq(executor.coins(0), address(DOLA));
        assertEq(executor.coins(1), address(DBR));
        assertEq(executor.POOL(), POOL);
        ISlipstreamFactory factory = ISlipstreamFactory(executor.ROUTER().factory());
        assertEq(factory.getPool(address(DOLA), address(DBR), 50), POOL);
    }

    function testRejectsInvalidOrdersBeforePullingFunds() public {
        vm.expectRevert(AeroDbrSwapExecutor.UnauthorizedCaller.selector);
        executor.exchange(1, 0, 1 ether, 1, RECEIVER);

        vm.startPrank(caller);
        vm.expectRevert(AeroDbrSwapExecutor.UnsupportedPair.selector);
        executor.exchange(1, 1, 1 ether, 1, RECEIVER);
        vm.expectRevert(AeroDbrSwapExecutor.UnsupportedPair.selector);
        executor.exchange(2, 0, 1 ether, 1, RECEIVER);
        vm.expectRevert(AeroDbrSwapExecutor.InvalidReceiver.selector);
        executor.exchange(1, 0, 1 ether, 1, address(0));
        vm.expectRevert(AeroDbrSwapExecutor.InvalidReceiver.selector);
        executor.exchange(1, 0, 1 ether, 1, address(executor));
        vm.expectRevert(AeroDbrSwapExecutor.InvalidAmount.selector);
        executor.exchange(1, 0, 0, 1, RECEIVER);
        vm.expectRevert(AeroDbrSwapExecutor.InvalidAmount.selector);
        executor.exchange(1, 0, 1 ether, 0, RECEIVER);
        vm.stopPrank();
        _assertClean();
    }

    function testPartialFillRevertsEvenWhenMinOutMet() public {
        uint256 amount = 5_000_000 ether;
        vm.prank(GOV);
        assertTrue(DBR.transfer(caller, amount));
        uint256 beforePool = DBR.balanceOf(POOL);
        uint256 beforeCaller = DBR.balanceOf(caller);
        vm.startPrank(caller);
        DBR.approve(address(executor), amount);
        vm.expectRevert(AeroDbrSwapExecutor.IncompleteSwap.selector);
        executor.exchange(1, 0, amount, 1, RECEIVER);
        vm.stopPrank();

        assertEq(DBR.balanceOf(caller), beforeCaller);
        assertEq(DBR.balanceOf(POOL), beforePool);
        assertEq(DOLA.balanceOf(RECEIVER), 0);
        _assertClean();
    }

    function testExactQuoteAndPreexistingDust() public {
        uint256 amount = 1_000 ether;
        uint256 quote = _quote(DBR, amount);
        vm.startPrank(GOV);
        DBR.transfer(address(executor), 1);
        DBR.transfer(caller, amount);
        vm.stopPrank();
        vm.startPrank(caller);
        DBR.approve(address(executor), amount);
        vm.expectRevert("Too little received");
        executor.exchange(1, 0, amount, quote + 1, RECEIVER);
        uint256 out = executor.exchange(1, 0, amount, quote, RECEIVER);
        vm.stopPrank();
        assertEq(out, quote);
        assertEq(DOLA.balanceOf(RECEIVER), quote);
        assertEq(DBR.balanceOf(address(executor)), 1);
        assertEq(DBR.allowance(address(executor), address(executor.ROUTER())), 0);
    }
}
