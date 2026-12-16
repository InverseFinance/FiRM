pragma solidity ^0.8.13;

import {ICurvePool} from "src/interfaces/ICurvePool.sol";
import {CurveSDolaLPHelperDynamic} from "src/util/CurveSDolaLPHelperDynamic.sol";
import "test/marketForkTests/SDolascrvUSDYearnV2MarketForkTest.t.sol";
import {console} from "forge-std/console.sol";
import {IMultiMarketTransformHelper} from "src/interfaces/IMultiMarketTransformHelper.sol";
import {CurveTestALE} from "test/util/aleTests/CurveTestALE.sol";
import {YearnVaultV2Helper, IYearnVaultV2} from "src/util/YearnVaultV2Helper.sol";
import {ALEBaseSDolaLPDynYearnV2Test} from "test/util/aleTests/ALEBaseSDolaLPDynYearnV2.sol";

contract ALESDolascrvUSDYearnV2Test is
    ALEBaseSDolaLPDynYearnV2Test,
    SDolascrvUSDYearnV2MarketForkTest
{
    function setUp() public override {
        super.setUp();
        curvePool = ICurvePool(sDolascrvUSD);
        helper = CurveSDolaLPHelperDynamic(
            curveSDolaLPHelperDynamicAddr
        );
        vault = IYearnVaultV2(yearn);

        vm.startPrank(gov);
        DOLA.mint(address(this), 100000 ether);
        helper.setMarket(address(market), address(curvePool), 1, 2, yearn);
        ale = new CurveTestALE(newTriDBRAddr, gov);
        ale.setMarket(address(market), address(DOLA), address(helper), false);
        borrowController.allow(address(ale));
        vm.stopPrank();
        _seedTriDbrPool();
        userPkEscrow = address(market.predictEscrow(userPk));
    }

    function _seedTriDbrPool() internal {
        vm.prank(gov);
        DOLA.mint(address(this), 600000 ether);
        DOLA.approve(address(newTriDBRAddr), 600000 ether);
        deal(address(dbrAddr), address(this), 10000000 ether);
        deal(address(invAddr), address(this), 20000 ether);
        IERC20(dbrAddr).approve(address(newTriDBRAddr), 10000000 ether);
        IERC20(invAddr).approve(address(newTriDBRAddr), 20000 ether);
        uint[3] memory amounts;
        amounts[0] = 600000 ether;
        amounts[1] = 10000000 ether;
        amounts[2] = 20000 ether;

        ICurvePool(newTriDBRAddr).add_liquidity(amounts, 0);
    }
}
