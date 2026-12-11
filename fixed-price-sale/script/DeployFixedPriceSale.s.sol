// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PlantswapFixedPriceSale as Sale} from "../src/PlantswapFixedPriceSale.sol";

/**
 * Deploys PlantswapFixedPriceSale for real tokens (BSC mainnet). The sale starts paused: the owner funds it with
 * sale tokens, then calls unpause().
 *
 * Environment:
 *   SALE_TOKEN               token to sell (PLANT, 18 decimals)
 *   PAYMENT_TOKENS           comma-separated stablecoins, the first is the default (BUSD,USDT,USDC)
 *   OWNER                    admin, the foundation multisig
 *   FOUNDATION, BUYBACK, DEV_FUND   payees, split 45% / 45% / 10% (FOUNDATION_BPS, BUYBACK_BPS, DEV_FUND_BPS)
 *   PRICE                    USD with 18 decimals per 1 PLANT (0.02 USD = 20000000000000000)
 *   MIN_PRICE                optional price floor, default 0
 *   MAX_PRICE_INCREASE_BPS   optional, default 2000 (+20% per setPrice call)
 *   PRICE_INCREASE_COOLDOWN  optional seconds between price increases, default 86400 (1 day)
 *
 * forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc --account <keystore> --broadcast --verify
 */
contract DeployFixedPriceSale is Script {
    function run() external returns (Sale sale) {
        Sale.Config memory config = configFromEnv();
        vm.startBroadcast();
        sale = new Sale(config);
        vm.stopBroadcast();
        console2.log("PlantswapFixedPriceSale:", address(sale));
    }

    function configFromEnv() public view returns (Sale.Config memory c) {
        c.saleToken = IERC20(vm.envAddress("SALE_TOKEN"));
        c.owner = vm.envAddress("OWNER");
        c.price = vm.envUint("PRICE");
        c.minPrice = vm.envOr("MIN_PRICE", uint256(0));
        c.maxPriceIncreaseBps = vm.envOr("MAX_PRICE_INCREASE_BPS", uint256(2_000));
        c.priceIncreaseCooldown = vm.envOr("PRICE_INCREASE_COOLDOWN", uint256(1 days));

        address[] memory tokens = vm.envAddress("PAYMENT_TOKENS", ",");
        c.paymentTokens = new IERC20[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) {
            c.paymentTokens[i] = IERC20(tokens[i]);
        }

        c.payees = new Sale.Payee[](3);
        c.payees[0] = Sale.Payee(vm.envAddress("FOUNDATION"), uint16(vm.envOr("FOUNDATION_BPS", uint256(4_500))));
        c.payees[1] = Sale.Payee(vm.envAddress("BUYBACK"), uint16(vm.envOr("BUYBACK_BPS", uint256(4_500))));
        c.payees[2] = Sale.Payee(vm.envAddress("DEV_FUND"), uint16(vm.envOr("DEV_FUND_BPS", uint256(1_000))));
    }
}
