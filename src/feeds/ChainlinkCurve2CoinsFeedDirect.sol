// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IChainlinkFeed} from "src/interfaces/IChainlinkFeed.sol";
import {ICurvePool} from "src/interfaces/ICurvePool.sol";
import {IERC20} from "src/interfaces/IERC20.sol";

/// @notice Prices either coin of a Curve TwoCrypto pool using a Chainlink USD feed for the other coin.
contract ChainlinkCurve2CoinsFeedDirect {
    error InvalidTargetIndex(uint256 index);
    error UnsupportedSourceDecimals(uint8 sourceDecimals);

    int256 private constant PRICE_SCALE = 1e18;

    IChainlinkFeed public immutable assetToUsd;
    uint8 public immutable assetToUsdDecimals;
    ICurvePool public immutable curvePool;
    uint256 public immutable targetIndex;
    string public description;

    constructor(address _assetToUsd, address _curvePool, uint256 _targetIndex) {
        if (_targetIndex > 1) revert InvalidTargetIndex(_targetIndex);
        IChainlinkFeed source = IChainlinkFeed(_assetToUsd);
        uint8 sourceDecimals = source.decimals();
        // 10 ** 76 is the largest power of ten that fits in int256.
        if (sourceDecimals > 94) revert UnsupportedSourceDecimals(sourceDecimals);
        ICurvePool pool = ICurvePool(_curvePool);

        assetToUsd = source;
        assetToUsdDecimals = sourceDecimals;
        curvePool = pool;
        targetIndex = _targetIndex;
        description = string.concat(IERC20(pool.coins(_targetIndex)).symbol(), " / USD");
    }

    /// @dev Round metadata comes from Chainlink. updatedAt measures the USD source's freshness.
    function latestRoundData()
        public
        view
        returns (uint80 roundId, int256 usdPrice, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound)
    {
        int256 assetPrice;
        (roundId, assetPrice, startedAt, updatedAt, answeredInRound) = assetToUsd.latestRoundData();
        assetPrice = _normalizePrice(assetPrice, assetToUsdDecimals);

        // TwoCrypto quotes coin 1 in units of coin 0.
        int256 ema = int256(curvePool.price_oracle());
        usdPrice = targetIndex == 0 ? assetPrice * PRICE_SCALE / ema : assetPrice * ema / PRICE_SCALE;
    }

    function latestAnswer() external view returns (int256 answer) {
        (, answer,,,) = latestRoundData();
    }

    function decimals() public pure returns (uint8) {
        return 18;
    }

    function _normalizePrice(int256 price, uint8 sourceDecimals) private pure returns (int256) {
        if (sourceDecimals < 18) return price * int256(uint256(10) ** (18 - sourceDecimals));
        if (sourceDecimals > 18) return price / int256(uint256(10) ** (sourceDecimals - 18));
        return price;
    }
}
