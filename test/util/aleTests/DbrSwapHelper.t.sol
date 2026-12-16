// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ERC20} from "lib/openzeppelin-contracts/contracts/token/ERC20/ERC20.sol";
import {IDbrSwap} from "src/interfaces/IDbrSwap.sol";
import {DbrSwapHelper} from "src/util/DbrSwapHelper.sol";
import {Ownable} from "src/util/Ownable.sol";

contract SwapToken is ERC20 {
    constructor() ERC20("Token", "T") {}

    function mint(address receiver, uint256 amount) external {
        _mint(receiver, amount);
    }

    function balances(address receiver) external view returns (uint256) {
        return balanceOf(receiver);
    }
}

contract SwapHarness is DbrSwapHelper {
    constructor() DbrSwapHelper(msg.sender) {}

    function buy(uint256 amount, uint256 minimum, address receiver) external {
        _buyDbr(amount, minimum, receiver);
    }

    function sell(uint256 amount, uint256 minimum, address receiver) external {
        _sellDbr(amount, minimum, receiver);
    }
}

contract TestDbrSwap is IDbrSwap {
    address public immutable override caller;
    SwapToken immutable dola;
    SwapToken immutable dbr;

    enum Fill {
        Full,
        Partial,
        Short,
        Misreported,
        WrongReceiver
    }
    Fill public fill;

    constructor(address helper, SwapToken _dola, SwapToken _dbr) {
        caller = helper;
        dola = _dola;
        dbr = _dbr;
    }

    function setFill(Fill value) external {
        fill = value;
    }

    function buyDbr(uint256 amount, uint256, address receiver) external override returns (uint256) {
        require(msg.sender == caller && dola.allowance(caller, address(this)) == amount);
        dola.transferFrom(caller, address(this), fill == Fill.Partial ? amount - 1 : amount);
        uint256 output = fill == Fill.Short ? amount - 1 : amount;
        dbr.mint(fill == Fill.WrongReceiver ? address(this) : receiver, output);
        return fill == Fill.Misreported ? output + 1 : output;
    }

    function sellDbr(uint256 amount, uint256, address receiver) external override returns (uint256) {
        require(msg.sender == caller && dbr.allowance(caller, address(this)) == amount);
        dbr.transferFrom(caller, address(this), amount);
        dola.mint(receiver, amount);
        return amount;
    }
}

contract DbrSwapHelperTest is Test {
    SwapToken constant DOLA = SwapToken(0x865377367054516e17014CcdED1e7d814EDC9ce4);
    SwapToken constant DBR = SwapToken(0xAD038Eb671c44b853887A7E32528FaB35dC5D710);
    SwapHarness helper;
    TestDbrSwap route;

    function setUp() public {
        bytes memory code = address(new SwapToken()).code;
        vm.etch(address(DOLA), code);
        vm.etch(address(DBR), code);
        helper = new SwapHarness();
        route = new TestDbrSwap(address(helper), DOLA, DBR);
        DOLA.mint(address(helper), 10 ether);
    }

    function testUnsetRouteAllowsOnlyNoSwap() public {
        helper.buy(0, 0, address(this));
        helper.sell(0, 0, address(this));
        vm.expectRevert(DbrSwapHelper.InvalidDbrSwap.selector);
        helper.buy(1, 1, address(this));
    }

    function testOnlyGovCanSetMatchingRoute() public {
        vm.prank(address(1));
        vm.expectRevert(Ownable.NotGov.selector);
        helper.setDbrSwap(route);
        vm.expectRevert(DbrSwapHelper.InvalidDbrSwap.selector);
        helper.setDbrSwap(IDbrSwap(address(0)));
        TestDbrSwap other = new TestDbrSwap(address(this), DOLA, DBR);
        vm.expectRevert(DbrSwapHelper.InvalidDbrSwap.selector);
        helper.setDbrSwap(other);
        assertEq(address(helper.dbrSwap()), address(0));
    }

    function testSwitchRouteWithoutStandingApprovals() public {
        helper.setDbrSwap(route);
        helper.buy(1 ether, 1 ether, address(helper));
        TestDbrSwap next = new TestDbrSwap(address(helper), DOLA, DBR);
        helper.setDbrSwap(next);
        helper.sell(1 ether, 1 ether, address(this));
        assertEq(DOLA.balanceOf(address(this)), 1 ether);
        assertEq(DOLA.balanceOf(address(helper)), 9 ether);
        assertEq(DOLA.balanceOf(address(route)), 1 ether);
        assertEq(DBR.balanceOf(address(next)), 1 ether);
        assertEq(DOLA.allowance(address(helper), address(route)), 0);
        assertEq(DBR.allowance(address(helper), address(next)), 0);
    }

    function testRejectsInvalidOrders() public {
        helper.setDbrSwap(route);
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.buy(1, 0, address(this));
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.sell(1, 0, address(this));
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.buy(1, 1, address(0));
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.buy(1, 1, address(route));
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.sell(1, 1, address(route));
        vm.expectRevert(DbrSwapHelper.InvalidDbrOrder.selector);
        helper.buy(0, 1, address(this));
    }

    function testRejectsIncompleteOrMisreportedFills() public {
        helper.setDbrSwap(route);
        DBR.mint(address(this), 100 ether);
        for (uint256 i = 1; i <= uint256(TestDbrSwap.Fill.WrongReceiver); ++i) {
            route.setFill(TestDbrSwap.Fill(i));
            vm.expectRevert(DbrSwapHelper.IncompleteDbrSwap.selector);
            helper.buy(1 ether, 1 ether, address(this));
            assertEq(DBR.balanceOf(address(this)), 100 ether);
            assertEq(DOLA.balanceOf(address(helper)), 10 ether);
            assertEq(DOLA.allowance(address(helper), address(route)), 0);
        }
    }
}
