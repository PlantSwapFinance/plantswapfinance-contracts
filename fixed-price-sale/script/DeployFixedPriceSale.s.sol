// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PlantswapFixedPriceSale as Sale} from "../src/PlantswapFixedPriceSale.sol";

/**
 * Deploys PlantswapFixedPriceSale on BSC mainnet with the PlantSwap addresses below. The sale starts paused: the
 * owner funds it with PLANT, then calls unpause().
 *
 * Environment:
 *   PRICE                    required, USD with 18 decimals per 1 PLANT (0.0087 USD = 8700000000000000)
 *   MIN_PRICE                optional price floor, default 0
 *   MAX_PRICE_INCREASE_BPS   optional, default 2000 (+20% per setPrice call)
 *   PRICE_INCREASE_COOLDOWN  optional seconds between price increases, default 86400 (1 day)
 *   SALE_TOKEN, PAYMENT_TOKENS (comma-separated, first = default), OWNER, FOUNDATION, BUYBACK, OPERATING
 *                            optional overrides of the addresses below
 *
 * forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc                                      # simulate
 * forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc --account <keystore> --broadcast --verify
 */
contract DeployFixedPriceSale is Script {
    address constant PLANT = 0x58BA5Bd8872ec18BD360a9592149daed2fC57c69;
    address constant BUSD = 0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56;
    address constant USDT = 0x55d398326f99059fF775485246999027B3197955; // BSC-USD
    address constant USDC = 0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d; // Binance-Peg USDC

    /// Main PlantSwap.finance wallet, owner (admin) of the sale.
    address constant OWNER = 0x54195fd92Ce010B4273A5948A1061b40Dd944De4;
    /// PlantSwap foundation, 45%.
    address constant FOUNDATION = 0xcab64A8d400FD7d9F563292E6135285FD9E54980;
    /// Buy back and burn wallet (also used by Vertical Garden), 45%: buys PLANT at market price and burns it.
    address constant BUYBACK = 0xE5EA440fF25472B09BA31371BF154ed05f1d0182;
    /// Operating expenses, 10%.
    address constant OPERATING = 0x48Ed3104659C4ae85Ca655Bb37B1E6737ADc67B3;

    function run() external returns (Sale sale) {
        Sale.Config memory config = configFromEnv();
        vm.startBroadcast();
        sale = new Sale(config);
        vm.stopBroadcast();
        console2.log("PlantswapFixedPriceSale:", address(sale));
    }

    function configFromEnv() public view returns (Sale.Config memory c) {
        c.saleToken = IERC20(vm.envOr("SALE_TOKEN", PLANT));
        c.owner = vm.envOr("OWNER", OWNER);
        c.price = vm.envUint("PRICE");
        c.minPrice = vm.envOr("MIN_PRICE", uint256(0));
        c.maxPriceIncreaseBps = vm.envOr("MAX_PRICE_INCREASE_BPS", uint256(2_000));
        c.priceIncreaseCooldown = vm.envOr("PRICE_INCREASE_COOLDOWN", uint256(1 days));

        address[] memory defaults = new address[](3);
        defaults[0] = BUSD;
        defaults[1] = USDT;
        defaults[2] = USDC;
        address[] memory tokens = vm.envOr("PAYMENT_TOKENS", ",", defaults);
        c.paymentTokens = new IERC20[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) {
            c.paymentTokens[i] = IERC20(tokens[i]);
        }

        c.payees = new Sale.Payee[](3);
        c.payees[0] = Sale.Payee(vm.envOr("FOUNDATION", FOUNDATION), 4_500);
        c.payees[1] = Sale.Payee(vm.envOr("BUYBACK", BUYBACK), 4_500);
        c.payees[2] = Sale.Payee(vm.envOr("OPERATING", OPERATING), 1_000);
    }
}
