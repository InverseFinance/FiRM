// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.13;

import {FiRMBaseTest} from "test/FiRMBaseTest.sol";
import {MockExchangeProxy} from "test/util/aleTests/ALEBaseSimpleForkTest.t.sol";
import {IERC20} from "src/interfaces/IERC20.sol";
import {IMarket} from "src/interfaces/IMarket.sol";
import {DolaBorrowingRights} from "src/DBR.sol";
import {IChainlinkFeed} from "src/Oracle.sol";
import {Market, IBorrowController, IDolaBorrowingRights, IOracle} from "src/Market.sol";
import {ALE, IERC3156FlashBorrower, IERC3156FlashLender} from "src/util/ALE.sol";
import {CurveHelper} from "src/util/CurveHelper.sol";
import {OffchainAbstractHelper} from "src/util/OffchainAbstractHelper.sol";

contract BorrowTestDbrPool {
    address[3] public coins;

    constructor(address dola, address dbr) {
        coins[0] = dola;
        coins[1] = dbr;
    }

    function exchange(uint256 i, uint256 j, uint256 amount, uint256 minOut, address receiver)
        external
        returns (uint256)
    {
        require(amount >= minOut, "Insufficient output");
        require(IERC20(coins[i]).transferFrom(msg.sender, address(this), amount));
        require(IERC20(coins[j]).transfer(receiver, amount));
        return amount;
    }
}

contract BorrowTestFlashLender is IERC3156FlashLender {
    function flashLoan(IERC3156FlashBorrower receiver, address token, uint256 amount, bytes calldata data)
        external
        returns (bool)
    {
        require(IERC20(token).transfer(address(receiver), amount));
        bytes32 result = receiver.onFlashLoan(msg.sender, token, amount, 0, data);
        require(result == keccak256("ERC3156FlashBorrower.onFlashLoan"));
        require(IERC20(token).transferFrom(address(receiver), address(this), amount));
        return true;
    }
}

contract ALEBorrowControllerTest is FiRMBaseTest {
    address constant DBR_ADDRESS = 0xAD038Eb671c44b853887A7E32528FaB35dC5D710;
    address constant WETH_ADDRESS = 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2;
    bytes32 constant BORROW =
        keccak256("BorrowOnBehalf(address caller,address from,uint256 amount,uint256 nonce,uint256 deadline)");
    bytes32 constant WITHDRAW =
        keccak256("WithdrawOnBehalf(address caller,address from,uint256 amount,uint256 nonce,uint256 deadline)");
    uint256 constant BORROWER_KEY = 1;
    uint256 constant COLLATERAL = 1 ether;
    uint256 constant DOLA_AMOUNT = 0.5 ether;
    address borrower;
    BorrowTestDbrPool dbrPool;

    function setUp() public {
        initialize(
            replenishmentPriceBps,
            collateralFactorBps,
            replenishmentIncentiveBps,
            liquidationBonusBps,
            callOnDepositCallback
        );
        borrower = vm.addr(BORROWER_KEY);
        gibWeth(borrower, COLLATERAL);
        vm.etch(DBR_ADDRESS, address(dbr).code);
        vm.copyStorage(address(dbr), DBR_ADDRESS);
        dbrPool = new BorrowTestDbrPool(address(DOLA), DBR_ADDRESS);
        vm.prank(gov);
        DolaBorrowingRights(DBR_ADDRESS).mint(address(dbrPool), 1 ether);
    }

    function test_AllowlistedCurveHelperBuysDbrForPlainWallet() public {
        CurveHelper helper = new CurveHelper(address(dbrPool), gov);
        vm.prank(gov);
        borrowController.allow(address(helper));
        uint256 dolaForDbr = 0.25 ether;
        ALE.Permit memory permit = _permit(address(helper), DOLA_AMOUNT + dolaForDbr);

        vm.startPrank(borrower, borrower);
        WETH.approve(address(helper), COLLATERAL);
        helper.depositBuyDbrAndBorrowOnBehalf(
            IMarket(address(market)),
            COLLATERAL,
            DOLA_AMOUNT,
            dolaForDbr,
            dolaForDbr,
            permit.deadline,
            permit.v,
            permit.r,
            permit.s
        );
        vm.stopPrank();

        assertEq(DOLA.balanceOf(borrower), DOLA_AMOUNT);
        assertEq(DolaBorrowingRights(DBR_ADDRESS).balanceOf(borrower), dolaForDbr);
        assertEq(market.debts(borrower), DOLA_AMOUNT + dolaForDbr);
    }

    function test_AllowlistedALELeveragesForPlainWallet() public {
        _openLeveragedPosition(true);
    }

    function test_PlainWalletLeveragesAndCanDeleverageAfterRevocation() public {
        (ALE ale, MockExchangeProxy proxy, uint256 boughtCollateral) = _openLeveragedPosition(false);
        vm.prank(gov);
        borrowController.deny(address(ale));

        ALE.Permit memory permit = _signPermit(WITHDRAW, address(ale), boughtCollateral);
        ALE.DBRHelper memory dbrData;
        bytes memory swapData = abi.encodeCall(proxy.swapDolaOut, (IERC20(address(WETH)), boughtCollateral));
        vm.prank(borrower, borrower);
        ale.deleveragePosition(
            DOLA_AMOUNT, address(market), address(proxy), boughtCollateral, swapData, permit, "", dbrData
        );
        assertEq(market.debts(borrower), 0);
        assertEq(market.predictEscrow(borrower).balance(), COLLATERAL);
    }

    function test_PlainWalletDepositsETHAndBorrows() public {
        _assertNativeBorrow(false);
    }

    function test_PlainWalletDepositsETHAndBorrowsWithDbrPurchase() public {
        _assertNativeBorrow(true);
    }

    function _openLeveragedPosition(bool withDeposit)
        internal
        returns (ALE ale, MockExchangeProxy exchangeProxy, uint256 boughtCollateral)
    {
        ale = new ALE(address(dbrPool), gov);
        exchangeProxy = new MockExchangeProxy(address(oracle), address(DOLA));
        vm.etch(address(ale.flash()), address(new BorrowTestFlashLender()).code);
        gibDOLA(address(ale.flash()), DOLA_AMOUNT);
        boughtCollateral = convertDolaToWeth(DOLA_AMOUNT);
        gibWeth(address(exchangeProxy), boughtCollateral);

        vm.startPrank(gov);
        ale.setMarket(address(market), address(WETH), address(0), true);
        ale.allowProxy(address(exchangeProxy));
        borrowController.allow(address(ale));
        vm.stopPrank();

        ALE.Permit memory permit = _permit(address(ale), DOLA_AMOUNT);
        ALE.DBRHelper memory noDbrPurchase;
        bytes memory swapData = abi.encodeCall(exchangeProxy.swapDolaIn, (IERC20(address(WETH)), DOLA_AMOUNT));
        vm.startPrank(borrower, borrower);
        if (withDeposit) {
            WETH.approve(address(ale), COLLATERAL);
            ale.depositAndLeveragePosition(
                COLLATERAL,
                DOLA_AMOUNT,
                address(market),
                address(exchangeProxy),
                swapData,
                permit,
                "",
                noDbrPurchase,
                true
            );
        } else {
            WETH.approve(address(market), COLLATERAL);
            market.deposit(COLLATERAL);
            ale.leveragePosition(
                DOLA_AMOUNT, address(market), address(exchangeProxy), swapData, permit, "", noDbrPurchase
            );
        }
        vm.stopPrank();

        assertEq(market.debts(borrower), DOLA_AMOUNT);
        assertEq(market.predictEscrow(borrower).balance(), COLLATERAL + boughtCollateral);
        assertEq(DOLA.balanceOf(address(ale.flash())), DOLA_AMOUNT);
    }

    function _assertNativeBorrow(bool buyDbr) internal {
        vm.etch(WETH_ADDRESS, address(WETH).code);
        market = new Market(
            gov,
            address(fed),
            pauseGuardian,
            address(escrowImplementation),
            IDolaBorrowingRights(address(dbr)),
            IERC20(WETH_ADDRESS),
            IOracle(address(oracle)),
            collateralFactorBps,
            replenishmentIncentiveBps,
            liquidationBonusBps,
            callOnDepositCallback
        );
        CurveHelper helper = new CurveHelper(address(dbrPool), gov);
        vm.startPrank(gov);
        dbr.addMarket(address(market));
        oracle.setFeed(WETH_ADDRESS, IChainlinkFeed(address(ethFeed)), 18);
        borrowController.setDailyLimit(address(market), 1 ether);
        market.setBorrowController(IBorrowController(address(borrowController)));
        borrowController.allow(address(helper));
        vm.stopPrank();
        gibDOLA(address(market), 1 ether);
        vm.deal(borrower, COLLATERAL);
        uint256 dolaForDbr = buyDbr ? 0.25 ether : 0;
        ALE.Permit memory permit = _permit(address(helper), DOLA_AMOUNT + dolaForDbr);
        IMarket firmMarket = IMarket(address(market));

        vm.prank(borrower, borrower);
        if (buyDbr) {
            helper.depositNativeEthBuyDbrAndBorrowOnBehalf{value: COLLATERAL}(
                firmMarket, DOLA_AMOUNT, dolaForDbr, dolaForDbr, permit.deadline, permit.v, permit.r, permit.s
            );
        } else {
            helper.depositNativeEthAndBorrowOnBehalf{value: COLLATERAL}(
                firmMarket, DOLA_AMOUNT, permit.deadline, permit.v, permit.r, permit.s
            );
        }
        assertEq(market.predictEscrow(borrower).balance(), COLLATERAL);
        assertEq(market.debts(borrower), DOLA_AMOUNT + dolaForDbr);
        assertEq(DOLA.balanceOf(borrower), DOLA_AMOUNT);
        assertEq(DolaBorrowingRights(DBR_ADDRESS).balanceOf(borrower), dolaForDbr);
    }

    function test_BorrowingHelpersRejectContractCallers() public {
        _expectBorrowGuards(address(dbrPool));
    }

    function test_BorrowingHelpersRequireCallerToBeTheOrigin() public {
        address caller = makeAddr("caller");
        assertEq(caller.code.length, 0);
        _expectBorrowGuards(caller);
    }

    function test_BorrowingHelpersRejectDelegatedWallet() public {
        vm.signAndAttachDelegation(address(dbrPool), BORROWER_KEY);
        assertGt(borrower.code.length, 0);
        _expectBorrowGuards(borrower);
    }

    function test_HelperCutoverRevokesBorrowingAndKeepsRepayment() public {
        CurveHelper legacy = new CurveHelper(address(dbrPool), gov);
        CurveHelper replacement = new CurveHelper(address(dbrPool), gov);
        vm.startPrank(gov);
        borrowController.allow(address(legacy));
        borrowController.allow(address(replacement));
        borrowController.deny(address(legacy));
        vm.stopPrank();

        IMarket firmMarket = IMarket(address(market));
        ALE.Permit memory legacyPermit = _permit(address(legacy), DOLA_AMOUNT);
        ALE.Permit memory replacementPermit = _permit(address(replacement), DOLA_AMOUNT);
        vm.startPrank(borrower, borrower);
        WETH.approve(address(market), COLLATERAL);
        market.deposit(COLLATERAL);
        vm.expectRevert("Denied by borrow controller");
        legacy.buyDbrAndBorrowOnBehalf(
            firmMarket, DOLA_AMOUNT, 0, 0, legacyPermit.deadline, legacyPermit.v, legacyPermit.r, legacyPermit.s
        );
        replacement.buyDbrAndBorrowOnBehalf(
            firmMarket,
            DOLA_AMOUNT,
            0,
            0,
            replacementPermit.deadline,
            replacementPermit.v,
            replacementPermit.r,
            replacementPermit.s
        );
        assertEq(market.debts(borrower), DOLA_AMOUNT);
        DOLA.approve(address(legacy), DOLA_AMOUNT);
        legacy.sellDbrAndRepayOnBehalf(firmMarket, DOLA_AMOUNT, 0, 0);
        vm.stopPrank();
        assertEq(market.debts(borrower), 0);
    }

    function _expectBorrowGuards(address caller) internal {
        CurveHelper helper = new CurveHelper(address(dbrPool), gov);
        ALE ale = new ALE(address(dbrPool), gov);
        IMarket firmMarket = IMarket(address(market));
        ALE.Permit memory permit;
        ALE.DBRHelper memory dbrPurchase;
        bytes4 expected = OffchainAbstractHelper.BorrowCallerNotDirectEOA.selector;

        vm.startPrank(caller, borrower);
        vm.expectRevert(expected);
        helper.buyDbrAndBorrowOnBehalf(firmMarket, 1, 0, 0, 0, 0, 0, 0);
        vm.expectRevert(expected);
        helper.depositBuyDbrAndBorrowOnBehalf(firmMarket, 1, 1, 0, 0, 0, 0, 0, 0);
        vm.expectRevert(expected);
        helper.depositNativeEthBuyDbrAndBorrowOnBehalf(firmMarket, 1, 0, 0, 0, 0, 0, 0);
        vm.expectRevert(expected);
        helper.depositNativeEthAndBorrowOnBehalf(firmMarket, 1, 0, 0, 0, 0);
        vm.expectRevert(expected);
        ale.leveragePosition(1, address(market), address(0), "", permit, "", dbrPurchase);
        vm.expectRevert(expected);
        ale.depositAndLeveragePosition(1, 1, address(market), address(0), "", permit, "", dbrPurchase, true);
        vm.stopPrank();
    }

    function _permit(address caller, uint256 amount) internal view returns (ALE.Permit memory permit) {
        return _signPermit(BORROW, caller, amount);
    }

    function _signPermit(bytes32 action, address caller, uint256 amount)
        internal
        view
        returns (ALE.Permit memory permit)
    {
        permit.deadline = block.timestamp;
        bytes32 borrowHash =
            keccak256(abi.encode(action, caller, borrower, amount, market.nonces(borrower), permit.deadline));
        bytes32 digest = keccak256(abi.encodePacked("\x19\x01", market.DOMAIN_SEPARATOR(), borrowHash));
        (permit.v, permit.r, permit.s) = vm.sign(BORROWER_KEY, digest);
    }
}
