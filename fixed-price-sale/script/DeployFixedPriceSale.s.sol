// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PlantswapFixedPriceSale} from "../src/PlantswapFixedPriceSale.sol";

/**
 * Deploys PlantswapFixedPriceSale. The sale starts paused: fund it with sale tokens, then call unpause().
 *
 * Environment:
 *   SALE_TOKEN            token to sell (PLANT, 18 decimals)
 *   PAYMENT_TOKEN         stablecoin received (BUSD)
 *   OWNER                 admin, the foundation multisig (it must call acceptOwnership only if ownership is moved later)
 *   PAYMENT_RECIPIENT     treasury receiving the stablecoin
 *   PRICE                 payment token base units per 1 whole sale token (e.g. 0.02 BUSD = 20000000000000000)
 *   MIN_PRICE             optional price floor, default 0
 *   MAX_PRICE_INCREASE_BPS optional, default 2000 (+20% per setPrice call)
 *   PRICE_INCREASE_COOLDOWN optional seconds between price increases, default 86400 (1 day)
 *
 * forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc_testnet --account deployer --broadcast --verify
 */
contract DeployFixedPriceSale is Script {
    function run() external returns (PlantswapFixedPriceSale sale) {
        IERC20 saleToken = IERC20(vm.envAddress("SALE_TOKEN"));
        IERC20 paymentToken = IERC20(vm.envAddress("PAYMENT_TOKEN"));
        address owner = vm.envAddress("OWNER");
        address recipient = vm.envAddress("PAYMENT_RECIPIENT");
        uint256 price = vm.envUint("PRICE");
        uint256 minPrice = vm.envOr("MIN_PRICE", uint256(0));
        uint256 maxIncreaseBps = vm.envOr("MAX_PRICE_INCREASE_BPS", uint256(2_000));
        uint256 cooldown = vm.envOr("PRICE_INCREASE_COOLDOWN", uint256(1 days));

        vm.startBroadcast();
        sale = new PlantswapFixedPriceSale(
            saleToken, paymentToken, owner, recipient, price, minPrice, maxIncreaseBps, cooldown
        );
        vm.stopBroadcast();

        console2.log("PlantswapFixedPriceSale:", address(sale));
    }
}
