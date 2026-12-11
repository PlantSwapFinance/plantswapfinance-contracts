// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {PlantswapFixedPriceSale as Sale} from "../../src/PlantswapFixedPriceSale.sol";
import {FaucetToken} from "./FaucetToken.sol";

/**
 * BSC testnet (97) rehearsal: PLANT and the stablecoins have no testnet deployment, so this deploys faucet
 * versions (tPLANT, tBUSD, tUSDT, tUSDC; anyone can mint 10 000 per call), deploys the sale with the broadcaster as
 * owner, funds it with 1 000 000 tPLANT and opens it.
 *
 * Environment (all optional):
 *   FOUNDATION, BUYBACK, OPERATING   payees, default: the broadcaster for all three
 *   PRICE                           default 0.02 USD (20000000000000000)
 *
 * forge script script/testnet/DeployTestnetSale.s.sol --rpc-url bsc_testnet --account <keystore> --broadcast --verify
 */
contract DeployTestnetSale is Script {
    uint256 constant STOCK = 1_000_000e18;

    function run() external {
        vm.startBroadcast();
        address me = msg.sender;

        FaucetToken plant = new FaucetToken("PlantSwap Test", "tPLANT", 18);
        FaucetToken busd = new FaucetToken("Test BUSD", "tBUSD", 18);
        FaucetToken usdt = new FaucetToken("Test USDT", "tUSDT", 18);
        FaucetToken usdc = new FaucetToken("Test USDC", "tUSDC", 18);

        Sale.Config memory c;
        c.saleToken = IERC20(address(plant));
        c.owner = me;
        c.price = vm.envOr("PRICE", uint256(0.02e18));
        c.maxPriceIncreaseBps = 2_000;
        c.priceIncreaseCooldown = 10 minutes; // short, to rehearse price changes
        c.paymentTokens = new IERC20[](3);
        c.paymentTokens[0] = IERC20(address(busd));
        c.paymentTokens[1] = IERC20(address(usdt));
        c.paymentTokens[2] = IERC20(address(usdc));
        c.payees = new Sale.Payee[](3);
        c.payees[0] = Sale.Payee(vm.envOr("FOUNDATION", me), 4_500);
        c.payees[1] = Sale.Payee(vm.envOr("BUYBACK", me), 4_500);
        c.payees[2] = Sale.Payee(vm.envOr("OPERATING", me), 1_000);

        Sale sale = new Sale(c);
        plant.mintOnce(address(sale), STOCK);
        sale.unpause();
        vm.stopBroadcast();

        console2.log("tPLANT:", address(plant));
        console2.log("tBUSD :", address(busd));
        console2.log("tUSDT :", address(usdt));
        console2.log("tUSDC :", address(usdc));
        console2.log("PlantswapFixedPriceSale:", address(sale));
    }
}
