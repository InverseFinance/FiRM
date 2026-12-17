// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.20;

import {ALEZeroTriDbrFork} from "./ALEDbrSwapFork.t.sol";
import {ALEDeploy} from "scripts/ALEDeploy.s.sol";
import {ALE} from "src/util/ALE.sol";
import {AeroDbrSwapExecutor} from "src/util/AeroDbrSwapExecutor.sol";
import {CurveHelper} from "src/util/CurveHelper.sol";

contract ALEDeployForkTest is ALEZeroTriDbrFork {
    address internal constant SOURCE = 0x43Fa5E63253b00D5e34f42e711D734A058142055;
    address internal constant MARKET = 0x63Df5e23Db45a2066508318f172bA45B9CD37035;
    address internal constant PROXY = 0xF75584eF6673aD213a685a1B58Cc0330B8eA22Cf;
    uint256 internal constant DEPLOYER_KEY = uint256(keccak256("test deployer"));
    ALEDeploy internal script;
    AeroDbrSwapExecutor internal executor;

    function setUp() public {
        _forkWithoutTriDbr();
        script = new ALEDeploy();
        executor = new AeroDbrSwapExecutor();
        vm.setEnv("ALE_DBR_EXECUTOR", vm.toString(address(executor)));
        vm.setEnv("PRIVATE_KEY", vm.toString(DEPLOYER_KEY));
        vm.setEnv("ALE_GOV", vm.toString(GOV));
        vm.setEnv("ALE_SOURCE", vm.toString(SOURCE));
        vm.setEnv("ALE_MARKETS", vm.toString(MARKET));
        vm.setEnv("ALE_EXCHANGE_PROXIES", vm.toString(PROXY));
    }

    function testResumeBeforeSwapInstallation() public {
        ALE pending = new ALE(vm.addr(DEPLOYER_KEY));
        assertEq(address(pending.dbrSwap()), address(0));
        (ALE resumed, CurveHelper[] memory helpers) = script.resume(pending, new CurveHelper[](0));
        assertEq(address(resumed), address(pending));
        assertEq(address(resumed.dbrSwap()), address(executor));
        script.verify(resumed, helpers);
    }

    function testVerifyRejectsUnexpectedExecutorCode() public {
        (ALE ale, CurveHelper[] memory helpers) = script.run();
        address swap = address(ale.dbrSwap());
        vm.etch(swap, hex"60006000fd");
        vm.expectRevert(abi.encodeWithSelector(ALEDeploy.InvalidReplacement.selector, swap));
        script.verify(ale, helpers);
    }

    function testRejectsDifferentExecutorWithIdenticalCode() public {
        (ALE ale, CurveHelper[] memory helpers) = script.run();
        AeroDbrSwapExecutor other = new AeroDbrSwapExecutor();
        vm.prank(ale.gov());
        ale.setDbrSwap(other);
        vm.expectRevert(abi.encodeWithSelector(ALEDeploy.InvalidReplacement.selector, address(other)));
        script.verify(ale, helpers);
    }

    function testDeploymentAndResumeWithoutCurveReads() public {
        (ALE ale, CurveHelper[] memory helpers) = script.run();
        script.verify(ale, helpers);
        assertEq(helpers.length, 0);
        assertEq(ale.pendingGov(), GOV);
        assertTrue(ale.isExchangeProxy(PROXY));
        address swap = address(ale.dbrSwap());
        assertEq(swap, address(executor));
        (ALE resumed,) = script.resume(ale, helpers);
        assertEq(address(resumed), address(ale));
        assertEq(address(resumed.dbrSwap()), swap);
        vm.prank(GOV);
        ale.claimPendingGov();
        script.verify(ale, helpers);
        (resumed,) = script.resume(ale, helpers);
        assertEq(address(resumed.dbrSwap()), swap);
    }
}
