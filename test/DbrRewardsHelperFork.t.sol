// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {AeroDbrSwapForkBase} from "test/util/AeroDbrSwapForkBase.sol";
import {AeroDbrSwapExecutor} from "src/util/AeroDbrSwapExecutor.sol";
import {DbrHelper} from "src/util/DbrHelper.sol";
import {INVEscrow} from "src/escrows/INVEscrow.sol";
import {IMarket} from "src/interfaces/IMarket.sol";

contract DbrRewardsHelperForkTest is AeroDbrSwapForkBase {
    DbrHelper internal constant HELPER = DbrHelper(0x3363Ad5780316Fd5180Bb9F34297B533fb9cB335);
    address internal constant USER = address(0xa11ce);
    INVEscrow internal escrow;
    uint256 internal marketAllowance;

    function setUp() public {
        _forkWithoutTriDbr();
        assertEq(address(HELPER.curvePool()), TRI_DBR);
        assertEq(HELPER.gov(), GOV);
        caller = address(HELPER);
        marketAllowance = DOLA.allowance(caller, WETH_MARKET);

        vm.prank(GOV);
        assertTrue(INV.transfer(USER, 2_000 ether));
        IMarket market = HELPER.INV_MARKET();
        vm.startPrank(USER, USER);
        INV.approve(address(market), 2_000 ether);
        market.deposit(2_000 ether);
        escrow = INVEscrow(address(market.escrows(USER)));
        escrow.setClaimer(caller, true);
        vm.stopPrank();

        executor = new AeroDbrSwapExecutor();
        vm.prank(GOV);
        HELPER.setCurvePool(address(executor), 0, 1, 2);
    }

    function testSwitchAndRollbackPreserveUserAndMarketPermissions() public {
        assertEq(address(HELPER.curvePool()), address(executor));
        assertEq(executor.coins(2), address(INV));
        assertEq(DBR.allowance(caller, address(executor)), type(uint256).max);
        assertEq(DBR.allowance(caller, TRI_DBR), 0);
        assertGt(marketAllowance, 0);
        assertEq(DOLA.allowance(caller, WETH_MARKET), marketAllowance);
        assertTrue(escrow.claimers(caller));

        _restoreCurveCode();
        vm.prank(GOV);
        HELPER.setCurvePool(TRI_DBR, 0, 1, 2);
        assertEq(address(HELPER.curvePool()), TRI_DBR);
        assertEq(DBR.allowance(caller, address(executor)), 0);
        assertEq(DBR.allowance(caller, TRI_DBR), type(uint256).max);
        assertTrue(escrow.claimers(caller));
    }

    function testClaimOnly() public {
        uint256 rewards = _accrue();
        vm.prank(USER, USER);
        (uint256 out, uint256 invOut, uint256 repaid, uint256 left) = HELPER.claimAndSell(_claim(0, 0, 0), _noRepay());
        assertEq(out + invOut + repaid, 0);
        assertEq(left, rewards);
        assertEq(DBR.balanceOf(RECEIVER), rewards);
        _assertClean();
    }

    function testFuzzSellFractionOfClaim(uint16 bps) public {
        _sell(uint256(bound(bps, 1, 10_000)));
    }

    function testSellAll() public {
        _sell(10_000);
    }

    function _sell(uint256 bps) internal {
        uint256 rewards = _accrue();
        uint256 spent = rewards * bps / 10_000;
        uint256 beforeDbr = DBR.balanceOf(POOL);
        uint256 beforeDola = DOLA.balanceOf(POOL);
        vm.prank(USER, USER);
        (uint256 out, uint256 invOut, uint256 repaid, uint256 left) = HELPER.claimAndSell(_claim(bps, 0, 1), _noRepay());
        assertEq(DBR.balanceOf(POOL) - beforeDbr, spent);
        assertEq(beforeDola - DOLA.balanceOf(POOL), out);
        assertGt(out, 0);
        assertEq(invOut + repaid, 0);
        assertEq(DOLA.balanceOf(RECEIVER), out);
        assertEq(left, rewards - spent);
        assertEq(DBR.balanceOf(RECEIVER), left);
        _assertClean();
    }

    function testRepayHalfOfProceeds() public {
        _repay(false);
    }

    function testRepayCappedAtRemainingDebt() public {
        _repay(true);
    }

    function _repay(bool capDebt) internal {
        IMarket market = IMarket(WETH_MARKET);
        vm.prank(GOV);
        assertTrue(DBR.transfer(USER, 1_000 ether));
        deal(address(WETH), USER, 10 ether);
        vm.startPrank(USER, USER);
        WETH.approve(WETH_MARKET, 10 ether);
        market.depositAndBorrow(10 ether, 4_000 ether);
        if (capDebt) {
            DOLA.approve(WETH_MARKET, 4_000 ether);
            market.repay(USER, 4_000 ether - 1);
        }
        vm.stopPrank();

        _accrue();
        uint256 debt = market.debts(USER);
        vm.prank(USER, USER);
        (uint256 out,, uint256 repaid,) =
            HELPER.claimAndSell(_claim(10_000, 0, 1), DbrHelper.Repay(WETH_MARKET, USER, capDebt ? 10_000 : 5_000));
        assertGt(repaid, 0);
        assertEq(repaid, capDebt ? debt : out / 2);
        assertEq(market.debts(USER), debt - repaid);
        assertEq(DOLA.balanceOf(RECEIVER), out - repaid);
        assertGt(out, repaid);
        _assertClean();
    }

    function testRevertsInvOnlyClaim() public {
        _assertRolledBack(_claim(0, 10_000, 0), abi.encodeWithSelector(AeroDbrSwapExecutor.UnsupportedPair.selector));
    }

    function testInvLegRevertsEarlierDolaSale() public {
        _assertRolledBack(_claim(5_000, 5_000, 1), abi.encodeWithSelector(AeroDbrSwapExecutor.UnsupportedPair.selector));
    }

    function testSlippageRollsBackClaim() public {
        _assertRolledBack(
            _claim(10_000, 0, type(uint256).max), abi.encodeWithSignature("Error(string)", "Too little received")
        );
    }

    function testPublicSaleCannotUseRewardsHelperApproval() public {
        vm.startPrank(GOV);
        assertTrue(DBR.transfer(caller, 10 ether));
        assertTrue(DBR.transfer(USER, 1 ether));
        vm.stopPrank();
        uint256 beforeHelper = DBR.balanceOf(caller);
        uint256 beforeUser = DBR.balanceOf(USER);
        uint256 quote = _quote(DBR, 1 ether);
        vm.startPrank(USER);
        vm.expectRevert();
        executor.sellDbr(1 ether, quote, RECEIVER);
        DBR.approve(address(executor), 1 ether);
        assertEq(executor.sellDbr(1 ether, quote, RECEIVER), quote);
        vm.stopPrank();
        assertEq(DBR.balanceOf(USER), beforeUser - 1 ether);
        assertEq(DOLA.balanceOf(RECEIVER), quote);
        assertEq(DBR.balanceOf(caller), beforeHelper);
        assertEq(DBR.allowance(caller, address(executor)), type(uint256).max);
        _assertClean();
    }


    function testCannotBuyDbrThroughRewards() public {
        vm.expectRevert(AeroDbrSwapExecutor.UnsupportedPair.selector);
        vm.prank(caller);
        executor.exchange(0, 1, 1 ether, 1, RECEIVER);
    }

    function _assertRolledBack(DbrHelper.ClaimAndSell memory claim, bytes memory reason) internal {
        uint256 rewards = _accrue();
        uint256 beforePool = DBR.balanceOf(POOL);
        vm.expectRevert(reason);
        vm.prank(USER, USER);
        HELPER.claimAndSell(claim, _noRepay());
        assertEq(escrow.claimable(), rewards);
        assertEq(DBR.balanceOf(POOL), beforePool);
        assertEq(DOLA.balanceOf(RECEIVER), 0);
        assertEq(DBR.balanceOf(RECEIVER), 0);
        _assertClean();
    }

    function _accrue() internal returns (uint256 rewards) {
        vm.warp(block.timestamp + 30 days);
        rewards = escrow.claimable();
        assertGt(rewards, 10 ether);
    }

    function _claim(uint256 dolaBps, uint256 invBps, uint256 minDola)
        internal
        pure
        returns (DbrHelper.ClaimAndSell memory)
    {
        return DbrHelper.ClaimAndSell(RECEIVER, RECEIVER, USER, minDola, dolaBps, 1, invBps);
    }

    function _noRepay() internal pure returns (DbrHelper.Repay memory) {
        return DbrHelper.Repay(address(0), address(0), 0);
    }
}
