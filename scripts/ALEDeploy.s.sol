// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {Script, console2} from "forge-std/Script.sol";
import {AeroDbrSwapExecutor} from "src/util/AeroDbrSwapExecutor.sol";
import {Ownable} from "src/util/Ownable.sol";
import {Market} from "src/Market.sol";
import {ALE, IDBR} from "src/util/ALE.sol";
import {CurveHelper, ICurvePool} from "src/util/CurveHelper.sol";

contract ALEDeploy is Script {
    address internal constant DEFAULT_GOV = 0x926dF14a23BE491164dCF93f4c468A50ef659D5B;
    address internal constant DEFAULT_DBR_POOL = 0x66da369fC5dBBa0774Da70546Bd20F2B242Cd34d;
    address internal constant DOLA = 0x865377367054516e17014CcdED1e7d814EDC9ce4;
    address internal constant DBR = 0xAD038Eb671c44b853887A7E32528FaB35dC5D710;

    struct PoolSettings {
        ICurvePool pool;
        uint256 dolaIndex;
        uint256 dbrIndex;
    }

    struct Configuration {
        address governance;
        ALE source;
        AeroDbrSwapExecutor executor;
        address[] markets;
        ALE.Market[] marketSettings;
        address[] exchangeProxies;
        address[] curveSources;
        PoolSettings[] curvePools;
    }

    error InvalidGovernance();
    error InvalidDbrPool(address pool);
    error InvalidSource(address source);
    error InvalidMarket(address market);
    error InvalidExchangeProxy(address exchangeProxy);
    error MarketsRequired();
    error ExchangeProxiesRequired();
    error DuplicateAddress(address duplicate);
    error InvalidReplacement(address replacement);
    error UnexpectedGovernance(address replacement);
    error WrongCurveHelperCount();
    error PoolMismatch(address replacement);
    error MarketMismatch(address market);
    error ExchangeProxyMissing(address exchangeProxy);

    function run() external returns (ALE ale, CurveHelper[] memory curveHelpers) {
        Configuration memory config = _readConfiguration();
        return _deployAndConfigure(config, ALE(payable(address(0))), new CurveHelper[](config.curveSources.length));
    }

    // Use zero for a replacement whose deployment transaction did not land.
    function resume(ALE ale, CurveHelper[] calldata curveHelpers) external returns (ALE, CurveHelper[] memory) {
        return _deployAndConfigure(_readConfiguration(), ale, curveHelpers);
    }

    function verify(ALE ale, CurveHelper[] calldata curveHelpers) external view {
        Configuration memory config = _readConfiguration();
        _checkReplacements(config, ale, curveHelpers);
        _verifyConfiguration(config, ale, curveHelpers);
        _verifyHandover(ale, config.governance);
        for (uint256 i; i < curveHelpers.length; ++i) {
            _verifyHandover(curveHelpers[i], config.governance);
        }
    }

    function _deployAndConfigure(Configuration memory config, ALE ale, CurveHelper[] memory curveHelpers)
        internal
        returns (ALE, CurveHelper[] memory)
    {
        _checkReplacements(config, ale, curveHelpers);
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        address deployer = vm.addr(deployerKey);
        if (deployer == config.governance) revert InvalidGovernance();
        address bootstrapPool = vm.envOr("ALE_DBR_POOL", DEFAULT_DBR_POOL);

        vm.startBroadcast(deployerKey);
        if (address(ale) == address(0)) ale = new ALE(deployer);
        if (_canConfigure(ale, deployer, config.governance)) _configureALE(config, ale);
        for (uint256 i; i < curveHelpers.length; ++i) {
            if (address(curveHelpers[i]) == address(0)) curveHelpers[i] = new CurveHelper(bootstrapPool, deployer);
            if (_canConfigure(curveHelpers[i], deployer, config.governance)) {
                _configurePool(curveHelpers[i], config.curvePools[i]);
            }
        }

        _verifyConfiguration(config, ale, curveHelpers);
        _nominateGovernance(ale, config.governance);
        for (uint256 i; i < curveHelpers.length; ++i) {
            _nominateGovernance(curveHelpers[i], config.governance);
        }
        vm.stopBroadcast();

        console2.log("ALE deployed to", address(ale));
        console2.log("ALE version", ale.version());
        console2.log("ALE DBR swap", address(ale.dbrSwap()));
        for (uint256 i; i < curveHelpers.length; ++i) {
            console2.log("CurveHelper replacement", config.curveSources[i], address(curveHelpers[i]));
        }
        console2.log("Governance to claim each replacement", config.governance);
        return (ale, curveHelpers);
    }

    function _readConfiguration() internal view returns (Configuration memory config) {
        config.governance = vm.envOr("ALE_GOV", DEFAULT_GOV);
        if (config.governance == address(0)) revert InvalidGovernance();
        config.source = ALE(payable(vm.envAddress("ALE_SOURCE")));
        if (address(config.source).code.length == 0) revert InvalidSource(address(config.source));
        config.executor = AeroDbrSwapExecutor(vm.envAddress("ALE_DBR_EXECUTOR"));
        if (address(config.executor).codehash != keccak256(type(AeroDbrSwapExecutor).runtimeCode)) {
            revert InvalidReplacement(address(config.executor));
        }
        config.markets = vm.envAddress("ALE_MARKETS", ",");
        if (config.markets.length == 0) revert MarketsRequired();
        _checkDuplicates(config.markets);
        config.marketSettings = new ALE.Market[](config.markets.length);

        address[] memory empty = new address[](0);
        config.exchangeProxies = vm.envOr("ALE_EXCHANGE_PROXIES", ",", empty);
        _checkDuplicates(config.exchangeProxies);
        for (uint256 i; i < config.exchangeProxies.length; ++i) {
            address proxy = config.exchangeProxies[i];
            if (proxy.code.length == 0 || !config.source.isExchangeProxy(proxy)) revert InvalidExchangeProxy(proxy);
        }
        for (uint256 i; i < config.markets.length; ++i) {
            address market = config.markets[i];
            ALE.Market memory settings = _readMarket(config.source, market);
            if (
                market.code.length == 0 || !IDBR(DBR).markets(market) || address(settings.buySellToken).code.length == 0
                    || address(settings.collateral).code.length == 0
                    || address(settings.collateral) != address(Market(market).collateral())
                    || (address(settings.helper) == address(0)
                            ? settings.buySellToken != settings.collateral
                            : address(settings.helper).code.length == 0)
            ) revert InvalidMarket(market);
            if (settings.useProxy && config.exchangeProxies.length == 0) revert ExchangeProxiesRequired();
            config.marketSettings[i] = settings;
        }

        config.curveSources = vm.envOr("CURVE_HELPER_SOURCES", ",", empty);
        _checkDuplicates(config.curveSources);
        config.curvePools = new PoolSettings[](config.curveSources.length);
        for (uint256 i; i < config.curveSources.length; ++i) {
            address source = config.curveSources[i];
            if (source == address(config.source)) revert InvalidSource(source);
            config.curvePools[i] = _readPool(CurveHelper(payable(source)));
        }
    }

    function _readPool(CurveHelper source) internal view returns (PoolSettings memory settings) {
        if (address(source).code.length == 0) revert InvalidSource(address(source));
        settings = PoolSettings(source.curvePool(), source.dolaIndex(), source.dbrIndex());
        if (
            address(settings.pool).code.length == 0 || settings.pool.coins(settings.dolaIndex) != DOLA
                || settings.pool.coins(settings.dbrIndex) != DBR
        ) revert InvalidDbrPool(address(settings.pool));
    }

    function _readMarket(ALE ale, address market) internal view returns (ALE.Market memory settings) {
        (settings.buySellToken, settings.collateral, settings.helper, settings.useProxy) = ale.markets(market);
    }

    function _configureALE(Configuration memory config, ALE ale) internal {
        if (address(ale.dbrSwap()) == address(0)) ale.setDbrSwap(config.executor);
        for (uint256 i; i < config.exchangeProxies.length; ++i) {
            address proxy = config.exchangeProxies[i];
            if (!ale.isExchangeProxy(proxy)) ale.allowProxy(proxy);
        }
        for (uint256 i; i < config.markets.length; ++i) {
            address market = config.markets[i];
            ALE.Market memory settings = config.marketSettings[i];
            if (!_marketMatches(ale, market, settings)) {
                ale.setMarket(market, address(settings.buySellToken), address(settings.helper), settings.useProxy);
            }
        }
    }

    function _configurePool(CurveHelper helper, PoolSettings memory settings) internal {
        if (!_poolMatches(helper, settings)) {
            helper.setCurvePool(address(settings.pool), settings.dolaIndex, settings.dbrIndex);
        }
    }

    function _verifyConfiguration(Configuration memory config, ALE ale, CurveHelper[] memory curveHelpers)
        internal
        view
    {
        address swap = address(ale.dbrSwap());
        if (swap != address(config.executor)) revert InvalidReplacement(swap);
        for (uint256 i; i < config.markets.length; ++i) {
            address market = config.markets[i];
            if (!_marketMatches(ale, market, config.marketSettings[i])) revert MarketMismatch(market);
        }
        for (uint256 i; i < config.exchangeProxies.length; ++i) {
            address proxy = config.exchangeProxies[i];
            if (!ale.isExchangeProxy(proxy)) revert ExchangeProxyMissing(proxy);
        }
        for (uint256 i; i < curveHelpers.length; ++i) {
            if (!_poolMatches(curveHelpers[i], config.curvePools[i])) revert PoolMismatch(address(curveHelpers[i]));
        }
    }

    function _marketMatches(ALE ale, address market, ALE.Market memory expected) internal view returns (bool) {
        ALE.Market memory actual = _readMarket(ale, market);
        return actual.buySellToken == expected.buySellToken && actual.collateral == expected.collateral
            && actual.helper == expected.helper && actual.useProxy == expected.useProxy;
    }

    function _poolMatches(CurveHelper helper, PoolSettings memory expected) internal view returns (bool) {
        return helper.curvePool() == expected.pool && helper.dolaIndex() == expected.dolaIndex
            && helper.dbrIndex() == expected.dbrIndex;
    }

    function _canConfigure(Ownable helper, address deployer, address governance) internal view returns (bool) {
        address governor = helper.gov();
        address pending = helper.pendingGov();
        if (governor == governance && pending == address(0)) return false;
        if (governor != deployer || (pending != address(0) && pending != governance)) {
            revert UnexpectedGovernance(address(helper));
        }
        return true;
    }

    function _nominateGovernance(Ownable helper, address governance) internal {
        if (helper.gov() != governance && helper.pendingGov() != governance) helper.setPendingGov(governance);
    }

    function _verifyHandover(Ownable helper, address governance) internal view {
        address pending = helper.pendingGov();
        if (helper.gov() == governance ? pending != address(0) : pending != governance) {
            revert UnexpectedGovernance(address(helper));
        }
    }

    function _checkReplacements(Configuration memory config, ALE ale, CurveHelper[] memory curveHelpers)
        internal
        view
    {
        if (curveHelpers.length != config.curveSources.length) revert WrongCurveHelperCount();
        _checkReplacement(config, address(ale), "ALE.sol:ALE");
        for (uint256 i; i < curveHelpers.length; ++i) {
            address replacement = address(curveHelpers[i]);
            if (replacement == address(0)) continue;
            _checkReplacement(config, replacement, "CurveHelper.sol:CurveHelper");
            if (replacement == address(ale)) revert DuplicateAddress(replacement);
            for (uint256 j; j < i; ++j) {
                if (replacement == address(curveHelpers[j])) revert DuplicateAddress(replacement);
            }
        }
    }

    function _checkReplacement(Configuration memory config, address replacement, string memory artifact) internal view {
        if (replacement == address(0)) return;
        if (replacement == address(config.source) || replacement.codehash != keccak256(vm.getDeployedCode(artifact))) {
            revert InvalidReplacement(replacement);
        }
        for (uint256 i; i < config.curveSources.length; ++i) {
            if (replacement == config.curveSources[i]) revert InvalidReplacement(replacement);
        }
    }

    function _checkDuplicates(address[] memory addresses) internal pure {
        for (uint256 i; i < addresses.length; ++i) {
            for (uint256 j; j < i; ++j) {
                if (addresses[i] == addresses[j]) revert DuplicateAddress(addresses[i]);
            }
        }
    }
}
