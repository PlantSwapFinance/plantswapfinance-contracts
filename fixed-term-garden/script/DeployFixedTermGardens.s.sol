// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {FixedTermGarden} from "../src/FixedTermGarden.sol";
import {IMasterGardener} from "../src/interfaces/IMasterGardener.sol";

/**
 * Deploys the three fixed term gardens (6 months, 1 year, 3 years) on BSC mainnet. They accept no deposit until the
 * MasterGardener owner adds each one as a pool and `activate(pid)` is called: see the README.
 *
 * Environment (optional overrides): MASTER_GARDENER, OWNER
 *
 * forge script script/DeployFixedTermGardens.s.sol --rpc-url bsc                                      # simulate
 * forge script script/DeployFixedTermGardens.s.sol --rpc-url bsc --account <keystore> --broadcast --verify
 */
contract DeployFixedTermGardens is Script {
    address constant MASTER_GARDENER = 0x350c56f201f5BcB23F019748123a02e53F8039C4;
    /// Main PlantSwap.finance wallet, also the owner of the MasterGardener.
    address constant OWNER = 0x54195fd92Ce010B4273A5948A1061b40Dd944De4;

    function run() external returns (FixedTermGarden[3] memory gardens) {
        IMasterGardener masterGardener = IMasterGardener(vm.envOr("MASTER_GARDENER", MASTER_GARDENER));
        address owner = vm.envOr("OWNER", OWNER);

        vm.startBroadcast();
        gardens[0] =
            new FixedTermGarden(masterGardener, 182 days, "PlantSwap Fixed Term Garden 6 Months", "fPLANT-6M", owner);
        gardens[1] =
            new FixedTermGarden(masterGardener, 365 days, "PlantSwap Fixed Term Garden 1 Year", "fPLANT-1Y", owner);
        gardens[2] =
            new FixedTermGarden(masterGardener, 1095 days, "PlantSwap Fixed Term Garden 3 Years", "fPLANT-3Y", owner);
        vm.stopBroadcast();

        for (uint256 i; i < gardens.length; ++i) {
            console2.log(gardens[i].symbol(), address(gardens[i]));
        }
    }
}
