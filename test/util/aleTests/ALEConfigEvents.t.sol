// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {ALE, IDBR} from "src/util/ALE.sol";
import {IMarket} from "src/interfaces/IMarket.sol";

contract ALEConfigEventsTest is Test {
    event ExchangeProxyUpdated(address indexed proxy, bool allowed);
    event NewMarket(
        address indexed market,
        address indexed buySellToken,
        address collateral,
        address indexed helper,
        bool useProxy
    );

    ALE ale;

    function setUp() public {
        ale = new ALE(address(this));
    }

    function testProxyEventsMatchPermissions() public {
        address proxy = makeAddr("proxy");

        vm.expectEmit(address(ale));
        emit ExchangeProxyUpdated(proxy, true);
        ale.allowProxy(proxy);
        assertTrue(ale.isExchangeProxy(proxy));

        vm.expectEmit(address(ale));
        emit ExchangeProxyUpdated(proxy, false);
        ale.denyProxy(proxy);
        assertFalse(ale.isExchangeProxy(proxy));
    }

    function testNewMarketReportsProxyModeOnUpdate() public {
        address dbr = 0xAD038Eb671c44b853887A7E32528FaB35dC5D710;
        address market = makeAddr("market");
        address token = makeAddr("token");
        address collateral = makeAddr("collateral");
        address helper = makeAddr("helper");
        vm.mockCall(dbr, abi.encodeCall(IDBR.markets, (market)), abi.encode(true));
        vm.mockCall(market, abi.encodeCall(IMarket.collateral, ()), abi.encode(collateral));

        vm.expectEmit(address(ale));
        emit NewMarket(market, token, collateral, helper, true);
        ale.setMarket(market, token, helper, true);

        vm.expectEmit(address(ale));
        emit NewMarket(market, token, collateral, helper, false);
        ale.setMarket(market, token, helper, false);
    }
}
