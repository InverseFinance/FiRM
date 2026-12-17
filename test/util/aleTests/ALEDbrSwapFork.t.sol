// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ALE} from "src/util/ALE.sol";
import {DbrSwapHelper, IDbrBalances} from "src/util/DbrSwapHelper.sol";
import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {DbrHelper} from "src/util/DbrHelper.sol";
import {AeroDbrSwapExecutor} from "src/util/AeroDbrSwapExecutor.sol";
import {IMarket} from "src/interfaces/IMarket.sol";
import {Market} from "src/Market.sol";
import {IERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/IERC20.sol";

interface IAleController {
    function minDebts(address market) external view returns (uint256);
    function operator() external view returns (address);
    function allow(address helper) external;
}

interface IAleQuoter {
    function quoteExactInputSingleV3(address pool, address input, uint256 amount, uint160 limit)
        external
        returns (uint256, uint160, uint32);
    function quoteExactOutputSingleV3(address pool, address input, uint256 amount, uint160 limit)
        external
        returns (uint256, uint160, uint32);
}

// Stand in for the external collateral aggregator only. Both DBR trades use the live Slipstream router.
contract AleCollateralSwap {
    function swap(IERC20 input, IERC20 output, uint256 amountIn, uint256 amountOut) external {
        require(input.transferFrom(msg.sender, address(this), amountIn));
        require(output.transfer(msg.sender, amountOut));
    }
}

contract DbrBuyHarness is DbrSwapHelper {
    constructor() DbrSwapHelper(msg.sender) {}

    function buy(uint256 amount, uint256 minimum, address receiver) external {
        _buyDbr(amount, minimum, receiver);
    }
}

abstract contract ALEZeroTriDbrFork is Test {
    IERC20 internal constant DOLA = IERC20(0x865377367054516e17014CcdED1e7d814EDC9ce4);
    IERC20 internal constant DBR = IERC20(0xAD038Eb671c44b853887A7E32528FaB35dC5D710);
    address internal constant TRI_DBR = 0x66da369fC5dBBa0774Da70546Bd20F2B242Cd34d;
    address internal constant GOV = 0x926dF14a23BE491164dCF93f4c468A50ef659D5B;

    function _forkWithoutTriDbr() internal {
        vm.createSelectFork("mainnet", 26_642_905);
        assertEq(block.chainid, 1);
        _emptyPool(DOLA);
        _emptyPool(DBR);
        _emptyPool(IERC20(0x41D5D79431A913C4aE7d69a668ecdfE5fF9DFB68));
        // Fail on any dependency on TriDBR, including deployment and quotes.
        vm.etch(TRI_DBR, hex"60006000fd");
    }

    function _emptyPool(IERC20 token) private {
        uint256 balance = token.balanceOf(TRI_DBR);
        vm.prank(TRI_DBR);
        assertTrue(token.transfer(address(0xdead), balance));
        assertEq(token.balanceOf(TRI_DBR), 0);
    }
}

contract ALEDbrSwapForkTest is ALEZeroTriDbrFork {
    IERC20 internal constant WETH = IERC20(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2);
    address internal constant WETH_MARKET = 0x63Df5e23Db45a2066508318f172bA45B9CD37035;
    address internal constant POOL = 0x602462247fF487FBf3E091f98D505F73a205e3A0;
    IAleQuoter internal constant QUOTER = IAleQuoter(0x1dDfeC5058180C207F55BB77D95AcDd0d8227868);
    ALE internal ale;
    AeroDbrSwapExecutor internal swap;
    uint256 internal minDebt;
    IMarket internal constant MARKET = IMarket(WETH_MARKET);
    uint256 internal constant USER_KEY = uint256(keccak256("ale-dbr-test-borrower"));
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
        ale = new ALE(GOV);
        swap = new AeroDbrSwapExecutor();
        vm.startPrank(GOV);
        ale.setDbrSwap(swap);
        ale.setMarket(WETH_MARKET, address(WETH), address(0), true);
        vm.stopPrank();
        IAleController controller = IAleController(address(Market(WETH_MARKET).borrowController()));
        minDebt = controller.minDebts(WETH_MARKET);
        vm.prank(controller.operator());
        controller.allow(address(ale));

        user = vm.addr(USER_KEY);
        assertEq(user.code.length, 0);
        vm.deal(user, 10 ether);
    }

    function _quote(IERC20 input, uint256 amount) internal returns (uint256 out) {
        (out,,) = QUOTER.quoteExactInputSingleV3(POOL, address(input), amount, 0);
        assertGt(out, 0);
    }

    function _assertClean() internal view {
        assertEq(DOLA.balanceOf(address(ale)), 0);
        assertEq(DBR.balanceOf(address(ale)), 0);
        assertEq(DOLA.balanceOf(address(swap)), 0);
        assertEq(DBR.balanceOf(address(swap)), 0);
        assertEq(DOLA.allowance(address(ale), address(swap)), 0);
        assertEq(DBR.allowance(address(ale), address(swap)), 0);
        assertEq(DOLA.allowance(address(swap), address(swap.ROUTER())), 0);
        assertEq(DBR.allowance(address(swap), address(swap.ROUTER())), 0);
        assertEq(DOLA.balanceOf(TRI_DBR), 0);
        assertEq(DBR.balanceOf(TRI_DBR), 0);
    }

    function testConfiguredRouteUsesExternalQuote() public {
        assertEq(address(ale.dbrSwap()), address(swap));
        assertEq(swap.POOL(), POOL);
        assertLe(address(ale).code.length, 24576);
        vm.expectRevert(DbrSwapHelper.UseExternalQuote.selector);
        ale.approximateDolaAndDbrNeeded(NET, 90 days, 8);
    }

    function testPublicSwapsChargeTheCallerAndPayTheReceiver() public {
        address receiver = address(0xb0b);
        deal(address(DOLA), user, 1 ether);
        uint256 quote = _quote(DOLA, 1 ether);
        vm.startPrank(user);
        DOLA.approve(address(swap), 1 ether);
        uint256 out = swap.buyDbr(1 ether, quote, receiver);
        vm.stopPrank();
        assertEq(DOLA.balanceOf(user), 0);
        assertEq(DBR.balanceOf(receiver), out);

        uint256 proceeds = _quote(DBR, out);
        vm.startPrank(receiver);
        DBR.approve(address(swap), out);
        assertEq(swap.sellDbr(out, proceeds, user), proceeds);
        vm.stopPrank();
        assertEq(DOLA.balanceOf(user), proceeds);
        assertEq(DBR.balanceOf(receiver), 0);
        _assertClean();
    }

    function testPublicSwapsRejectInvalidOrders() public {
        vm.expectRevert(AeroDbrSwapExecutor.InvalidReceiver.selector);
        swap.buyDbr(1 ether, 1, address(0));
        vm.expectRevert(AeroDbrSwapExecutor.InvalidReceiver.selector);
        swap.sellDbr(1 ether, 1, address(swap));
        vm.expectRevert(AeroDbrSwapExecutor.InvalidAmount.selector);
        swap.buyDbr(1 ether, 0, user);
        vm.expectRevert(AeroDbrSwapExecutor.InvalidAmount.selector);
        swap.sellDbr(0, 1, user);
    }

    function testSharedExecutorCanBeReplacedIndependently() public {
        DbrHelper rewards = DbrHelper(swap.REWARDS_HELPER());
        vm.prank(GOV);
        rewards.setCurvePool(address(swap), 0, 1, 2);
        _borrow();
        assertEq(DBR.allowance(address(rewards), address(swap)), type(uint256).max);
        _assertClean();

        AeroDbrSwapExecutor next = new AeroDbrSwapExecutor();
        vm.startPrank(GOV);
        ale.setDbrSwap(next);
        assertEq(address(rewards.curvePool()), address(swap));
        ale.setDbrSwap(swap);
        rewards.setCurvePool(address(next), 0, 1, 2);
        vm.stopPrank();
        assertEq(address(ale.dbrSwap()), address(swap));
        assertEq(DBR.allowance(address(rewards), address(swap)), 0);
        assertEq(DBR.allowance(address(rewards), address(next)), type(uint256).max);
    }


    function testPartialBuyReverts() public {
        DbrBuyHarness helper = new DbrBuyHarness();
        helper.setDbrSwap(new AeroDbrSwapExecutor());
        uint256 amount = 5_000_000 ether;
        deal(address(DOLA), address(helper), amount);
        uint256 beforePool = DOLA.balanceOf(POOL);
        vm.expectRevert(AeroDbrSwapExecutor.IncompleteSwap.selector);
        helper.buy(amount, 1, user);
        assertEq(DOLA.balanceOf(address(helper)), amount);
        assertEq(DOLA.balanceOf(POOL), beforePool);
        assertEq(DBR.balanceOf(user), 0);
    }

    function testPartialSaleReverts() public {
        uint256 amount = 5_000_000 ether;
        vm.prank(GOV);
        assertTrue(DBR.transfer(user, amount));
        vm.startPrank(user, user);
        DBR.approve(address(ale), amount);
        vm.expectRevert(AeroDbrSwapExecutor.IncompleteSwap.selector);
        ale.sellDbrAndRepayOnBehalf(MARKET, 1 ether, 1, amount);
        vm.stopPrank();
        assertEq(DBR.balanceOf(user), amount);
        _assertClean();
    }

    function testDbrReceivedAgainstDeficit() public {
        _borrow();
        vm.warp(block.timestamp + 365 days);
        assertEq(DBR.balanceOf(user), 0);
        DbrBuyHarness helper = new DbrBuyHarness();
        helper.setDbrSwap(new AeroDbrSwapExecutor());
        deal(address(DOLA), address(helper), 1 ether);
        uint256 beforeDbr = IDbrBalances(address(DBR)).balances(user);
        uint256 out = _quote(DOLA, 1 ether);
        helper.buy(1 ether, out, user);
        assertEq(IDbrBalances(address(DBR)).balances(user), beforeDbr + out);
        assertEq(DBR.balanceOf(user), 0);
    }

    function testExtensionBorrowsOnlyCost() public {
        _borrow();
        (uint256 cost, uint256 minimum,) = _size(MARKET.debts(user), 30);
        uint256 beforeDbr = DBR.balanceOf(user);
        ALE.Permit memory p = _permit(BORROW, cost);
        vm.prank(user, user);
        ale.buyDbrAndBorrowOnBehalf(MARKET, 0, cost, minimum, p.deadline, p.v, p.r, p.s);
        assertEq(MARKET.debts(user), NET + BUDGET + cost);
        assertGe(DBR.balanceOf(user), beforeDbr + minimum);
        assertEq(DOLA.balanceOf(user), NET);
        _assertClean();
    }

    // Finance the purchase itself and cover the full debt at the 30 bps minimum fill.
    function _size(uint256 principal, uint256 durationDays)
        internal
        returns (uint256 cost, uint256 minimum, uint256 quoted)
    {
        for (uint256 i; i < 12; ++i) {
            uint256 required = ((principal + cost) * durationDays + 364) / 365;
            uint256 target = (required * 10000 + 9969) / 9970;
            (cost,,) = QUOTER.quoteExactOutputSingleV3(POOL, address(DOLA), target, 0);
            cost = (cost + 1e10 - 1) / 1e10 * 1e10;
            quoted = _quote(DOLA, cost);
            minimum = quoted * 9970 / 10000;
            if (minimum * 365 >= (principal + cost) * durationDays) break;
        }
        assertGe(minimum * 365, (principal + cost) * durationDays);
    }

    function testSignedBuyWithSlippageCoversFinancedCost() public {
        (uint256 cost, uint256 minimum, uint256 quoted) = _size(NET, 90);
        ALE.Permit memory p = _permit(BORROW, NET + cost);
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, NET, cost, minimum, p.deadline, p.v, p.r, p.s
        );
        assertEq(MARKET.debts(user), NET + cost);
        assertEq(DBR.balanceOf(user), quoted);
        assertEq(DOLA.balanceOf(user), NET);
        _assertClean();
    }

    function testFuzzCoverageAtMinimumFill(uint32 daysSeed, uint96 amountSeed) public {
        uint256 durationDays = bound(daysSeed, 1, 365);
        uint256 principal = bound(amountSeed, minDebt, NET);
        (uint256 cost, uint256 minimum, uint256 quoted) = _size(principal, durationDays);
        ALE.Permit memory p = _permit(BORROW, principal + cost);
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, principal, cost, minimum, p.deadline, p.v, p.r, p.s
        );
        assertEq(DOLA.balanceOf(user), principal);
        assertEq(DBR.balanceOf(user), quoted);
        assertGe(minimum * 365, MARKET.debts(user) * durationDays);
        _assertClean();
    }

    function testBelowMinimumDebtStillReverts() public {
        uint256 principal = minDebt / 2;
        (uint256 cost, uint256 minimum,) = _size(principal, 90);
        assertLt(principal + cost, minDebt);
        ALE.Permit memory p = _permit(BORROW, principal + cost);
        vm.expectRevert("Denied by borrow controller");
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, principal, cost, minimum, p.deadline, p.v, p.r, p.s
        );
        assertEq(MARKET.debts(user), 0);
        _assertClean();
    }

    function testOldAlePermitIsRejected() public {
        address old = 0x43Fa5E63253b00D5e34f42e711D734A058142055;
        ALE.Permit memory p = _permitFor(old, BORROW, NET + BUDGET);
        vm.expectRevert("INVALID_SIGNER");
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, NET, BUDGET, MIN_DBR, p.deadline, p.v, p.r, p.s
        );
        assertEq(MARKET.debts(user), 0);
        assertEq(Market(WETH_MARKET).nonces(user), 0);
    }

    function testReplacementAndPreexistingDust() public {
        AeroDbrSwapExecutor previous = swap;
        swap = new AeroDbrSwapExecutor();
        vm.prank(GOV);
        ale.setDbrSwap(swap);
        deal(address(DOLA), address(swap), 1 ether);
        _borrow();
        assertGe(DBR.balanceOf(user), MIN_DBR);
        assertEq(DOLA.balanceOf(address(swap)), 1 ether);
        assertEq(DOLA.allowance(address(ale), address(previous)), 0);
        assertEq(DOLA.allowance(address(ale), address(swap)), 0);
        assertEq(DOLA.allowance(address(swap), address(swap.ROUTER())), 0);
    }

    function testFuzzSellWithExactQuote(uint96 size) public {
        _borrow();
        uint256 amount = bound(size, 1 ether, DBR.balanceOf(user));
        uint256 beforePool = DBR.balanceOf(POOL);
        uint256 out = _quote(DBR, amount);
        vm.startPrank(user, user);
        DBR.approve(address(ale), amount);
        ale.sellDbrAndRepayOnBehalf(MARKET, out, out, amount);
        vm.stopPrank();
        assertEq(DBR.balanceOf(POOL), beforePool + amount);
        assertEq(MARKET.debts(user), NET + BUDGET - out);
        assertEq(DOLA.balanceOf(user), NET);
        _assertClean();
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
        _assertClean();
    }

    function testErc20DepositAndBuyWithQuote() public {
        deal(address(WETH), user, 10 ether);
        uint256 quote = _quote(DOLA, BUDGET);
        ALE.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.startPrank(user, user);
        WETH.approve(address(ale), 10 ether);
        ale.depositBuyDbrAndBorrowOnBehalf(MARKET, 10 ether, NET, BUDGET, quote, p.deadline, p.v, p.r, p.s);
        vm.stopPrank();
        assertEq(MARKET.debts(user), NET + BUDGET);
        assertEq(DOLA.balanceOf(user), NET);
        assertEq(DBR.balanceOf(user), quote);
        _assertClean();
    }

    function testFuzzAutoBuyOnExistingCollateral(uint96 amount) public {
        uint256 budget = bound(amount, 1 ether, 250 ether);
        vm.prank(user, user);
        ale.depositNativeEthOnBehalf{value: 10 ether}(MARKET);
        ALE.Permit memory p = _permit(BORROW, NET + budget);
        uint256 beforePool = DOLA.balanceOf(POOL);
        vm.prank(user, user);
        ale.buyDbrAndBorrowOnBehalf(MARKET, NET, budget, 1, p.deadline, p.v, p.r, p.s);
        assertEq(MARKET.debts(user), NET + budget);
        assertEq(DOLA.balanceOf(POOL) - beforePool, budget);
        assertEq(DOLA.balanceOf(user), NET);
        assertGt(DBR.balanceOf(user), 0);
        _assertClean();
    }

    function testBuySlippageRevertsDepositDebtAndPermit() public {
        ALE.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.expectRevert("Too little received");
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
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
        DBR.approve(address(ale), 100 ether);
        DOLA.approve(address(ale), 500 ether);
        ale.sellDbrAndRepayOnBehalf(MARKET, 500 ether, 1, 100 ether);
        vm.stopPrank();

        uint256 proceeds = beforeDola - DOLA.balanceOf(POOL);
        assertGt(proceeds, 0);
        assertLt(proceeds, 500 ether);
        assertEq(DBR.balanceOf(user), beforeDbr - 100 ether);
        assertEq(DOLA.balanceOf(user), NET - 500 ether + proceeds);
        assertEq(MARKET.debts(user), NET + BUDGET - 500 ether);
        _assertClean();
    }

    function testSellAvailableBalanceRepayWithdrawAndRefund() public {
        _borrow();
        ALE.Permit memory p = _permit(WITHDRAW, 1 ether);
        uint256 beforePool = DOLA.balanceOf(POOL);
        uint256 requested = DBR.balanceOf(user);
        vm.warp(block.timestamp + 12);
        assertLt(DBR.balanceOf(user), requested);
        vm.startPrank(user, user);
        DBR.approve(address(ale), requested);
        ale.sellDbrRepayAndWithdrawOnBehalf(MARKET, 1 ether, 1 ether, requested, 1 ether, p.deadline, p.v, p.r, p.s);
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
        DBR.approve(address(ale), beforeDbr);
        vm.expectRevert("Too little received");
        ale.sellDbrAndRepayOnBehalf(MARKET, 1 ether, type(uint256).max, beforeDbr);
        vm.stopPrank();
        assertEq(DBR.balanceOf(user), beforeDbr);
        assertEq(DOLA.balanceOf(user), NET);
        assertEq(MARKET.debts(user), NET + BUDGET);
        _assertClean();
    }

    function testLeverageBuysAndDeleverageSellsDbr() public {
        AleCollateralSwap proxy = new AleCollateralSwap();
        vm.prank(GOV);
        ale.allowProxy(address(proxy));
        deal(address(WETH), user, 10 ether);
        deal(address(WETH), address(proxy), 1 ether);
        ALE.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.startPrank(user, user);
        WETH.approve(address(ale), 10 ether);
        ale.depositAndLeveragePosition(
            10 ether,
            NET,
            WETH_MARKET,
            address(proxy),
            abi.encodeCall(proxy.swap, (DOLA, WETH, NET, 1 ether)),
            p,
            "",
            ALE.DBRHelper(BUDGET, MIN_DBR, 0),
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
        DBR.approve(address(ale), bought);
        ale.deleveragePosition(
            NET,
            WETH_MARKET,
            address(proxy),
            1 ether,
            abi.encodeCall(proxy.swap, (WETH, DOLA, 1 ether, NET)),
            p,
            "",
            ALE.DBRHelper(bought, 1, 0)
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
        ALE.Permit memory p = _permit(BORROW, NET + BUDGET);
        vm.prank(user, user);
        ale.depositNativeEthBuyDbrAndBorrowOnBehalf{value: 10 ether}(
            MARKET, NET, BUDGET, MIN_DBR, p.deadline, p.v, p.r, p.s
        );
    }

    function _permit(bytes32 action, uint256 amount) internal view returns (ALE.Permit memory p) {
        return _permitFor(address(ale), action, amount);
    }

    function _permitFor(address caller, bytes32 action, uint256 amount) internal view returns (ALE.Permit memory p) {
        Market market = Market(WETH_MARKET);
        p.deadline = block.timestamp + 1 hours;
        bytes32 hash = keccak256(abi.encode(action, caller, user, amount, market.nonces(user), p.deadline));
        bytes32 digest = keccak256(abi.encodePacked(hex"1901", market.DOMAIN_SEPARATOR(), hash));
        (p.v, p.r, p.s) = vm.sign(USER_KEY, digest);
    }
}
