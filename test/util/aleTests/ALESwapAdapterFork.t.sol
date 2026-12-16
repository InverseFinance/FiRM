// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {AeroDbrSwapForkBase, IDbrExchange} from "test/util/AeroDbrSwapForkBase.sol";
import {AeroDbrSwap} from "src/util/AeroDbrSwap.sol";
import {ALESwapAdapter} from "src/util/ALESwapAdapter.sol";
import {ALEV2} from "src/util/ALEV2.sol";
import {IMarket} from "src/interfaces/IMarket.sol";
import {Market} from "src/Market.sol";
import {IERC20} from "openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

// Stand in for the external collateral aggregator only. Both DBR trades use the live Slipstream router.
contract CollateralSwapFixture {
    function swap(IERC20 input, IERC20 output, uint256 amountIn, uint256 amountOut) external {
        require(input.transferFrom(msg.sender, address(this), amountIn));
        require(output.transfer(msg.sender, amountOut));
    }
}

contract ALESwapAdapterForkTest is AeroDbrSwapForkBase {
    ALEV2 internal constant ALE = ALEV2(payable(0x43Fa5E63253b00D5e34f42e711D734A058142055));
    IMarket internal constant MARKET = IMarket(WETH_MARKET);
    uint256 internal constant USER_KEY = 0xa11ce;
    uint256 internal constant NET = 4_000 ether;
    uint256 internal constant BUDGET = 50 ether;
    uint256 internal constant MIN_DBR = (NET + BUDGET) * 90 days / uint256(365 days);
    bytes32 internal constant BORROW =
        keccak256("BorrowOnBehalf(address caller,address from,uint256 amount,uint256 nonce,uint256 deadline)");
    bytes32 internal constant WITHDRAW =
        keccak256("WithdrawOnBehalf(address caller,address from,uint256 amount,uint256 nonce,uint256 deadline)");
    address internal user;

    function setUp() public {
        _forkWithoutTriDbr();
        caller = address(ALE);
        assertEq(address(ALE.curvePool()), TRI_DBR);
        assertEq(ALE.gov(), GOV);
        user = vm.addr(USER_KEY);
        vm.deal(user, 10 ether);
        adapter = new ALESwapAdapter();
        vm.prank(GOV);
        ALE.setCurvePool(address(adapter), 0, 1);
    }

    function testSwitchAndRollback() public {
        assertEq(address(ALE.curvePool()), address(adapter));
        assertEq(ALE.dolaIndex(), 0);
        assertEq(ALE.dbrIndex(), 1);
        vm.expectRevert(AeroDbrSwap.UnsupportedPair.selector);
        adapter.coins(2);
        _restoreCurveCode();
        vm.prank(GOV);
        ALE.setCurvePool(TRI_DBR, 0, 1);
        assertEq(address(ALE.curvePool()), TRI_DBR);
    }

    function testLegacyCurveEstimatorIsUnavailable() public {
        vm.expectRevert();
        ALE.approximateDolaAndDbrNeeded(NET, 90 days, 8);
    }

    function testAutoBuyCoversFullDebtAndPaysNetBorrow() public {
        uint256 beforeDola = DOLA.balanceOf(POOL);
        uint256 beforeDbr = DBR.balanceOf(POOL);
        uint256 quote = _quote(DOLA, BUDGET);
        _borrow();
        assertEq(MARKET.debts(user), NET + BUDGET);
        assertEq(DOLA.balanceOf(user), NET);
        assertEq(DOLA.balanceOf(POOL) - beforeDola, BUDGET);
        assertEq(beforeDbr - DBR.balanceOf(POOL), DBR.balanceOf(user));
        assertEq(DBR.balanceOf(user), quote);
        assertGe(DBR.balanceOf(user), MIN_DBR);
        assertEq(DOLA.allowance(caller, address(adapter)), 0);
        _assertClean();
    }

    function testPartialBuyRollsBack() public {
        uint256 amount = 5_000_000 ether;
        deal(address(DOLA), caller, amount);
        uint256 beforePool = DOLA.balanceOf(POOL);
        vm.startPrank(caller);
        DOLA.approve(address(adapter), amount);
        vm.expectRevert(AeroDbrSwap.IncompleteSwap.selector);
        IDbrExchange(address(adapter)).exchange(0, 1, amount, 1, user);
        vm.stopPrank();
        assertEq(DOLA.balanceOf(caller), amount);
        assertEq(DOLA.balanceOf(POOL), beforePool);
        assertEq(DBR.balanceOf(user), 0);
        _assertClean();
    }

    function testErc20DepositAndBuyWithQuote() public {
        deal(address(WETH), user, 10 ether);
        uint256 quote = _quote(DOLA, BUDGET);
        ALEV2.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.startPrank(user, user);
        WETH.approve(caller, 10 ether);
        ALE.depositBuyDbrAndBorrowOnBehalf(MARKET, 10 ether, NET, BUDGET, quote, p.deadline, p.v, p.r, p.s);
        vm.stopPrank();
        assertEq(MARKET.debts(user), NET + BUDGET);
        assertEq(DOLA.balanceOf(user), NET);
        assertEq(DBR.balanceOf(user), quote);
        _assertClean();
    }

    function testFuzzAutoBuyOnExistingCollateral(uint96 amount) public {
        uint256 budget = bound(amount, 1 ether, 250 ether);
        vm.prank(user, user);
        ALE.depositNativeEthOnBehalf{value: 10 ether}(MARKET);
        ALEV2.Permit memory p = _permit(BORROW, NET + budget);
        uint256 beforePool = DOLA.balanceOf(POOL);
        vm.prank(user, user);
        ALE.buyDbrAndBorrowOnBehalf(MARKET, NET, budget, 1, p.deadline, p.v, p.r, p.s);
        assertEq(MARKET.debts(user), NET + budget);
        assertEq(DOLA.balanceOf(POOL) - beforePool, budget);
        assertEq(DOLA.balanceOf(user), NET);
        assertGt(DBR.balanceOf(user), 0);
        _assertClean();
    }

    function testBuySlippageRevertsDepositDebtAndPermit() public {
        ALEV2.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.expectRevert("Too little received");
        vm.prank(user, user);
        ALE.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, NET, BUDGET, type(uint256).max, p.deadline, p.v, p.r, p.s
        );
        assertEq(MARKET.debts(user), 0);
        assertEq(Market(WETH_MARKET).nonces(user), 0);
        assertEq(user.balance, 10 ether);
        assertEq(DBR.balanceOf(user), 0);
        _assertClean();
    }

    function testSellAndRepayPullsOnlyShortfall() public {
        _borrow();
        uint256 beforeDbr = DBR.balanceOf(user);
        uint256 beforeDola = DOLA.balanceOf(POOL);
        vm.startPrank(user, user);
        DBR.approve(caller, 100 ether);
        DOLA.approve(caller, 500 ether);
        ALE.sellDbrAndRepayOnBehalf(MARKET, 500 ether, 1, 100 ether);
        vm.stopPrank();

        uint256 proceeds = beforeDola - DOLA.balanceOf(POOL);
        assertGt(proceeds, 0);
        assertLt(proceeds, 500 ether);
        assertEq(DBR.balanceOf(user), beforeDbr - 100 ether);
        assertEq(DOLA.balanceOf(user), NET - 500 ether + proceeds);
        assertEq(MARKET.debts(user), NET + BUDGET - 500 ether);
        assertEq(DBR.allowance(caller, address(adapter)), 0);
        _assertClean();
    }

    function testSellAvailableBalanceRepayWithdrawAndRefund() public {
        _borrow();
        ALEV2.Permit memory p = _permit(WITHDRAW, 1 ether);
        uint256 beforePool = DOLA.balanceOf(POOL);
        uint256 available = DBR.balanceOf(user);
        vm.startPrank(user, user);
        DBR.approve(caller, available);
        ALE.sellDbrRepayAndWithdrawOnBehalf(MARKET, 1 ether, 1 ether, available + 1, 1 ether, p.deadline, p.v, p.r, p.s);
        vm.stopPrank();

        uint256 proceeds = beforePool - DOLA.balanceOf(POOL);
        assertGt(proceeds, 1 ether);
        assertEq(DBR.balanceOf(user), 0);
        assertEq(WETH.balanceOf(user), 1 ether);
        assertEq(DOLA.balanceOf(user), NET + proceeds - 1 ether);
        assertEq(MARKET.debts(user), NET + BUDGET - 1 ether);
        _assertClean();
    }

    function testSellSlippageRevertsRepayment() public {
        _borrow();
        uint256 beforeDbr = DBR.balanceOf(user);
        vm.startPrank(user, user);
        DBR.approve(caller, beforeDbr);
        vm.expectRevert("Too little received");
        ALE.sellDbrAndRepayOnBehalf(MARKET, 1 ether, type(uint256).max, beforeDbr);
        vm.stopPrank();
        assertEq(DBR.balanceOf(user), beforeDbr);
        assertEq(DOLA.balanceOf(user), NET);
        assertEq(MARKET.debts(user), NET + BUDGET);
        _assertClean();
    }

    function testLeverageBuysAndDeleverageSellsDbr() public {
        CollateralSwapFixture proxy = new CollateralSwapFixture();
        vm.prank(GOV);
        ALE.allowProxy(address(proxy));
        deal(address(WETH), user, 10 ether);
        deal(address(WETH), address(proxy), 1 ether);
        ALEV2.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.startPrank(user, user);
        WETH.approve(caller, 10 ether);
        ALE.depositAndLeveragePosition(
            10 ether,
            NET,
            WETH_MARKET,
            address(proxy),
            abi.encodeCall(proxy.swap, (DOLA, WETH, NET, 1 ether)),
            p,
            "",
            ALEV2.DBRHelper(BUDGET, MIN_DBR, 0),
            true
        );
        vm.stopPrank();
        uint256 bought = DBR.balanceOf(user);
        assertGe(bought, MIN_DBR);
        assertEq(MARKET.debts(user), NET + BUDGET);
        assertEq(WETH.balanceOf(address(MARKET.escrows(user))), 11 ether);
        _assertClean();

        p = _permit(WITHDRAW, 1 ether);
        uint256 beforeDola = DOLA.balanceOf(POOL);
        vm.startPrank(user, user);
        DBR.approve(caller, bought);
        ALE.deleveragePosition(
            NET,
            WETH_MARKET,
            address(proxy),
            1 ether,
            abi.encodeCall(proxy.swap, (WETH, DOLA, 1 ether, NET)),
            p,
            "",
            ALEV2.DBRHelper(bought, 1, 0)
        );
        vm.stopPrank();
        assertEq(MARKET.debts(user), BUDGET);
        assertEq(WETH.balanceOf(address(MARKET.escrows(user))), 10 ether);
        assertEq(DBR.balanceOf(user), 0);
        assertEq(DOLA.balanceOf(user), beforeDola - DOLA.balanceOf(POOL));
        assertGt(DOLA.balanceOf(user), 0);
        _assertClean();
    }

    function _borrow() internal {
        ALEV2.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.prank(user, user);
        ALE.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, NET, BUDGET, MIN_DBR, p.deadline, p.v, p.r, p.s
        );
    }

    function _permit(bytes32 action, uint256 amount) internal view returns (ALEV2.Permit memory p) {
        Market market = Market(WETH_MARKET);
        p.deadline = block.timestamp + 1 hours;
        bytes32 hash = keccak256(abi.encode(action, caller, user, amount, market.nonces(user), p.deadline));
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", market.DOMAIN_SEPARATOR(), hash));
        (p.v, p.r, p.s) = vm.sign(USER_KEY, digest);
    }
}
