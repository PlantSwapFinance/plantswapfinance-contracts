// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {PlantswapFixedPriceSale as Sale} from "../src/PlantswapFixedPriceSale.sol";
import {MockERC20, FeeOnTransferERC20, ReentrantERC20} from "./mocks/Mocks.sol";

contract PlantswapFixedPriceSaleTest is Test {
    MockERC20 plant;
    MockERC20 busd;
    Sale sale;

    address owner = makeAddr("owner");
    address treasury = makeAddr("treasury");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    uint256 constant PRICE = 0.02e18; // 0.02 BUSD per PLANT
    uint256 constant MIN_PRICE = 0.01e18;
    uint256 constant MAX_INCREASE_BPS = 2_000; // +20% per change
    uint256 constant COOLDOWN = 1 hours;
    uint256 constant STOCK = 1_000_000e18;

    event Purchased(address indexed buyer, uint256 tokenAmount, uint256 paid);
    event PriceUpdated(uint256 oldPrice, uint256 newPrice);

    function setUp() public {
        vm.warp(1_700_000_000);
        plant = new MockERC20("PlantSwap", "PLANT", 18);
        busd = new MockERC20("Binance USD", "BUSD", 18);
        sale = _deploy(IERC20(address(plant)), IERC20(address(busd)), PRICE);
        plant.mint(address(sale), STOCK);
        vm.prank(owner);
        sale.unpause();
        _fund(alice, busd, 1_000_000e18);
        _fund(bob, busd, 1_000_000e18);
    }

    function _deploy(IERC20 saleToken, IERC20 payToken, uint256 price) internal returns (Sale) {
        return new Sale(saleToken, payToken, owner, treasury, price, 0, MAX_INCREASE_BPS, COOLDOWN);
    }

    function _fund(address who, MockERC20 token, uint256 amount) internal {
        token.mint(who, amount);
    }

    function _buy(address who, uint256 amount) internal returns (uint256 cost) {
        cost = sale.quote(amount);
        vm.startPrank(who);
        busd.approve(address(sale), cost);
        sale.buy(amount);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ deployment

    function test_InitialState() public {
        Sale fresh = _deploy(IERC20(address(plant)), IERC20(address(busd)), PRICE);
        assertEq(address(fresh.saleToken()), address(plant));
        assertEq(address(fresh.paymentToken()), address(busd));
        assertEq(fresh.price(), PRICE);
        assertEq(fresh.owner(), owner);
        assertEq(fresh.paymentRecipient(), treasury);
        assertTrue(fresh.paused(), "starts paused");
        assertFalse(fresh.saleOpen());
        assertEq(fresh.tokensRemaining(), 0);
        assertEq(fresh.maxPerPurchase(), 0);
    }

    function test_ConstructorValidation() public {
        IERC20 p = IERC20(address(plant));
        IERC20 b = IERC20(address(busd));
        vm.expectRevert(Sale.ZeroAddress.selector);
        new Sale(IERC20(address(0)), b, owner, treasury, PRICE, 0, 0, 0);
        vm.expectRevert(Sale.ZeroAddress.selector);
        new Sale(p, b, owner, address(0), PRICE, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new Sale(p, b, address(0), treasury, PRICE, 0, 0, 0);
        vm.expectRevert(Sale.SameToken.selector);
        new Sale(p, p, owner, treasury, PRICE, 0, 0, 0);
        vm.expectRevert(Sale.InvalidPrice.selector);
        new Sale(p, b, owner, treasury, 0, 0, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceBelowMin.selector, PRICE, PRICE + 1));
        new Sale(p, b, owner, treasury, PRICE, PRICE + 1, 0, 0);
        MockERC20 sixDec = new MockERC20("Six", "SIX", 6);
        vm.expectRevert(abi.encodeWithSelector(Sale.UnsupportedDecimals.selector, uint8(6)));
        new Sale(IERC20(address(sixDec)), b, owner, treasury, PRICE, 0, 0, 0);
    }

    // ------------------------------------------------------------------ quote / rounding

    function test_QuoteWholeTokens() public view {
        assertEq(sale.quote(1e18), PRICE);
        assertEq(sale.quote(1_000e18), 20e18);
    }

    function test_QuoteRoundsUp() public view {
        // 1 wei of PLANT costs 0.02 wei of BUSD: rounds up to 1 wei.
        assertEq(sale.quote(1), 1);
        // 51 wei * 0.02 = 1.02 wei -> 2 wei
        assertEq(sale.quote(51), 2);
        // exact multiple, no rounding
        assertEq(sale.quote(50), 1);
    }

    function testFuzz_QuoteNeverShort(uint256 amount, uint256 price) public {
        amount = bound(amount, 1, 1e30);
        price = bound(price, 1, 1e30);
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(busd)), owner, treasury, price, 0, 0, 0);
        uint256 cost = s.quote(amount);
        // cost * 1e18 >= amount * price, and it overpays by less than 1 base unit
        assertGe(cost * 1e18, amount * price);
        assertLt(cost * 1e18 - amount * price, 1e18);
    }

    // ------------------------------------------------------------------ buy

    function test_Buy() public {
        uint256 amount = 1_000e18;
        uint256 cost = sale.quote(amount);
        vm.startPrank(alice);
        busd.approve(address(sale), cost);
        vm.expectEmit(true, false, false, true, address(sale));
        emit Purchased(alice, amount, cost);
        sale.buy(amount);
        vm.stopPrank();

        assertEq(plant.balanceOf(alice), amount);
        assertEq(busd.balanceOf(treasury), cost);
        assertEq(busd.balanceOf(address(sale)), 0, "payment is forwarded, never held");
        assertEq(sale.tokensRemaining(), STOCK - amount);
        assertEq(sale.totalSold(), amount);
        assertEq(sale.purchased(alice), amount);
    }

    function test_BuyFractionalAmountChargesRoundedUpCost() public {
        uint256 amount = 51; // costs 1.02 wei -> 2 wei
        _buy(alice, amount);
        assertEq(busd.balanceOf(treasury), 2);
        assertEq(plant.balanceOf(alice), 51);
    }

    function test_RevertWhen_ZeroAmount() public {
        vm.prank(alice);
        vm.expectRevert(Sale.ZeroAmount.selector);
        sale.buy(0);
    }

    function test_RevertWhen_ExceedsMaxPerPurchase() public {
        vm.prank(owner);
        sale.setMaxPerPurchase(100e18);
        vm.prank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Sale.ExceedsMaxPerPurchase.selector, 100e18 + 1, 100e18));
        sale.buy(100e18 + 1);
        _buy(alice, 100e18); // exactly the limit is fine
        assertEq(plant.balanceOf(alice), 100e18);
    }

    function test_RevertWhen_ExceedsMaxPerWallet() public {
        vm.prank(owner);
        sale.setMaxPerWallet(150e18);
        _buy(alice, 100e18);
        assertEq(sale.remainingForWallet(alice), 50e18);
        vm.startPrank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Sale.ExceedsMaxPerWallet.selector, 51e18, 50e18));
        sale.buy(51e18);
        sale.buy(50e18);
        vm.stopPrank();
        assertEq(sale.remainingForWallet(alice), 0);
        // other wallets are not affected
        _buy(bob, 150e18);
    }

    function test_RevertWhen_ExceedsRemaining() public {
        vm.prank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Sale.InsufficientTokens.selector, STOCK + 1, STOCK));
        sale.buy(STOCK + 1);
    }

    function test_SoldOut() public {
        _buy(alice, STOCK);
        assertEq(sale.tokensRemaining(), 0);
        assertFalse(sale.saleOpen());
        vm.prank(bob);
        busd.approve(address(sale), type(uint256).max);
        vm.prank(bob);
        vm.expectRevert(abi.encodeWithSelector(Sale.InsufficientTokens.selector, 1, 0));
        sale.buy(1);
        // topping up reopens the sale
        plant.mint(address(sale), 10e18);
        assertTrue(sale.saleOpen());
        _buy(bob, 10e18);
    }

    function test_SaleCap() public {
        vm.prank(owner);
        sale.setSaleCap(500e18);
        assertEq(sale.tokensRemaining(), 500e18);
        _buy(alice, 400e18);
        assertEq(sale.tokensRemaining(), 100e18);
        vm.prank(owner);
        sale.setSaleCap(300e18); // below totalSold
        assertEq(sale.tokensRemaining(), 0);
        assertFalse(sale.saleOpen());
        vm.prank(owner);
        sale.setSaleCap(0);
        assertEq(sale.tokensRemaining(), STOCK - 400e18);
    }

    function test_RevertWhen_InsufficientAllowance() public {
        uint256 cost = sale.quote(100e18);
        vm.startPrank(alice);
        busd.approve(address(sale), cost - 1);
        vm.expectRevert();
        sale.buy(100e18);
        vm.stopPrank();
    }

    function test_BuyWithMaxCost() public {
        uint256 cost = sale.quote(100e18);
        vm.startPrank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Sale.CostAboveMax.selector, cost, cost - 1));
        sale.buyWithMaxCost(100e18, cost - 1);
        sale.buyWithMaxCost(100e18, cost);
        vm.stopPrank();
        assertEq(plant.balanceOf(alice), 100e18);
    }

    function test_ExactApprovalProtectsAgainstPriceIncrease() public {
        uint256 cost = sale.quote(100e18);
        vm.prank(alice);
        busd.approve(address(sale), cost);
        vm.prank(owner);
        sale.setPrice(PRICE + 1);
        vm.prank(alice);
        vm.expectRevert(); // allowance too low for the new price
        sale.buy(100e18);
    }

    // ------------------------------------------------------------------ pause / window

    function test_Pause() public {
        vm.prank(owner);
        sale.pause();
        assertFalse(sale.saleOpen());
        vm.prank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.prank(alice);
        vm.expectRevert(Sale.SaleClosed.selector);
        sale.buy(1e18);
        vm.prank(owner);
        sale.unpause();
        assertTrue(sale.saleOpen());
        _buy(alice, 1e18);
    }

    function test_SaleWindow() public {
        uint64 start = uint64(block.timestamp + 1 days);
        uint64 end = uint64(block.timestamp + 2 days);
        vm.prank(owner);
        sale.setSaleWindow(start, end);
        vm.prank(alice);
        busd.approve(address(sale), type(uint256).max);

        assertFalse(sale.saleOpen());
        vm.prank(alice);
        vm.expectRevert(Sale.SaleClosed.selector);
        sale.buy(1e18);

        vm.warp(start);
        assertTrue(sale.saleOpen());
        vm.prank(alice);
        sale.buy(1e18);

        vm.warp(end);
        assertFalse(sale.saleOpen());
        vm.prank(alice);
        vm.expectRevert(Sale.SaleClosed.selector);
        sale.buy(1e18);
    }

    function test_RevertWhen_InvalidWindow() public {
        vm.startPrank(owner);
        vm.expectRevert(Sale.InvalidWindow.selector);
        sale.setSaleWindow(100, 100);
        sale.setSaleWindow(100, 0); // no end
        sale.setSaleWindow(0, 0); // no window
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ price changes

    function test_SetPriceDecreaseIsImmediate() public {
        vm.startPrank(owner);
        vm.expectEmit(false, false, false, true, address(sale));
        emit PriceUpdated(PRICE, 0.015e18);
        sale.setPrice(0.015e18);
        sale.setPrice(0.012e18);
        vm.stopPrank();
        assertEq(sale.price(), 0.012e18);
        assertEq(sale.quote(1e18), 0.012e18);
    }

    function test_SetPriceIncreaseCappedPerStep() public {
        uint256 max = (PRICE * 12_000) / 10_000;
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceIncreaseTooLarge.selector, max + 1, max));
        sale.setPrice(max + 1);
        sale.setPrice(max);
        vm.stopPrank();
        assertEq(sale.price(), max);
    }

    function test_SetPriceIncreaseCooldown() public {
        vm.startPrank(owner);
        sale.setPrice(0.021e18);
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceIncreaseTooSoon.selector, block.timestamp + COOLDOWN));
        sale.setPrice(0.022e18);
        // a decrease is still allowed during the cooldown
        sale.setPrice(0.0205e18);
        vm.warp(block.timestamp + COOLDOWN);
        sale.setPrice(0.022e18);
        vm.stopPrank();
        assertEq(sale.price(), 0.022e18);
    }

    function test_MinPriceFloor() public {
        vm.startPrank(owner);
        sale.setMinPrice(MIN_PRICE);
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceBelowMin.selector, MIN_PRICE - 1, MIN_PRICE));
        sale.setPrice(MIN_PRICE - 1);
        sale.setPrice(MIN_PRICE);
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceBelowMin.selector, MIN_PRICE, MIN_PRICE + 1));
        sale.setMinPrice(MIN_PRICE + 1); // floor cannot go above the current price
        vm.expectRevert(Sale.InvalidPrice.selector);
        sale.setPrice(0);
        vm.stopPrank();
    }

    function test_NoIncreaseLimitWhenBpsIsZero() public {
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(busd)), owner, treasury, PRICE, 0, 0, 0);
        vm.startPrank(owner);
        s.setPrice(PRICE * 10);
        s.setPrice(PRICE * 100);
        vm.stopPrank();
        assertEq(s.price(), PRICE * 100);
    }

    // ------------------------------------------------------------------ non-18 decimal payment token

    function test_SixDecimalPaymentToken() public {
        MockERC20 usdc = new MockERC20("USD Coin", "USDC", 6);
        // 0.02 USDC per PLANT = 20_000 base units
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(usdc)), owner, treasury, 20_000, 0, 0, 0);
        plant.mint(address(s), 1_000e18);
        vm.prank(owner);
        s.unpause();

        assertEq(s.quote(1e18), 20_000);
        assertEq(s.quote(1_000e18), 20e6);
        assertEq(s.quote(1), 1, "dust rounds up to 1 base unit");
        assertEq(s.quote(0.5e18), 10_000);

        usdc.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc.approve(address(s), 20e6);
        s.buy(1_000e18);
        vm.stopPrank();
        assertEq(usdc.balanceOf(treasury), 20e6);
        assertEq(plant.balanceOf(alice), 1_000e18);
    }

    // ------------------------------------------------------------------ fee-on-transfer

    function test_RevertWhen_FeeOnTransferPaymentToken() public {
        FeeOnTransferERC20 fot = new FeeOnTransferERC20(18);
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(fot)), owner, treasury, PRICE, 0, 0, 0);
        plant.mint(address(s), 1_000e18);
        vm.prank(owner);
        s.unpause();
        fot.mint(alice, 1_000e18);
        vm.startPrank(alice);
        fot.approve(address(s), type(uint256).max);
        vm.expectRevert(Sale.TransferAmountMismatch.selector);
        s.buy(100e18);
        vm.stopPrank();
    }

    function test_RevertWhen_FeeOnTransferSaleToken() public {
        FeeOnTransferERC20 fot = new FeeOnTransferERC20(18);
        Sale s = new Sale(IERC20(address(fot)), IERC20(address(busd)), owner, treasury, PRICE, 0, 0, 0);
        fot.mint(address(s), 1_000e18);
        vm.prank(owner);
        s.unpause();
        vm.startPrank(alice);
        busd.approve(address(s), type(uint256).max);
        vm.expectRevert(Sale.TransferAmountMismatch.selector);
        s.buy(100e18);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ reentrancy

    function test_RevertWhen_Reentrancy() public {
        ReentrantERC20 evil = new ReentrantERC20();
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(evil)), owner, treasury, PRICE, 0, 0, 0);
        plant.mint(address(s), 1_000e18);
        vm.prank(owner);
        s.unpause();
        evil.mint(alice, 1_000e18);
        evil.arm(address(s), 1e18);
        vm.startPrank(alice);
        evil.approve(address(s), type(uint256).max);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        s.buy(100e18);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ admin + access control

    function test_PaymentRecipientChange() public {
        address newTreasury = makeAddr("newTreasury");
        vm.prank(owner);
        sale.setPaymentRecipient(newTreasury);
        uint256 cost = _buy(alice, 10e18);
        assertEq(busd.balanceOf(newTreasury), cost);
        vm.prank(owner);
        vm.expectRevert(Sale.ZeroAddress.selector);
        sale.setPaymentRecipient(address(0));
    }

    function test_WithdrawUnsold() public {
        vm.prank(owner);
        sale.withdrawUnsold(treasury, 400_000e18);
        assertEq(plant.balanceOf(treasury), 400_000e18);
        assertEq(sale.tokensRemaining(), STOCK - 400_000e18);
    }

    function test_RescueTokens() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        other.mint(address(sale), 5e18);
        busd.mint(address(sale), 3e18); // sent by mistake
        vm.startPrank(owner);
        sale.rescueTokens(IERC20(address(other)), treasury, 5e18);
        sale.rescueTokens(IERC20(address(busd)), treasury, 3e18);
        vm.expectRevert(Sale.UseWithdrawUnsold.selector);
        sale.rescueTokens(IERC20(address(plant)), treasury, 1);
        vm.stopPrank();
        assertEq(other.balanceOf(treasury), 5e18);
        assertEq(busd.balanceOf(treasury), 3e18);
    }

    function test_OnlyOwner() public {
        bytes memory err = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice);
        vm.startPrank(alice);
        vm.expectRevert(err);
        sale.setPrice(1);
        vm.expectRevert(err);
        sale.setMinPrice(1);
        vm.expectRevert(err);
        sale.setMaxPerPurchase(1);
        vm.expectRevert(err);
        sale.setMaxPerWallet(1);
        vm.expectRevert(err);
        sale.setSaleCap(1);
        vm.expectRevert(err);
        sale.setSaleWindow(0, 0);
        vm.expectRevert(err);
        sale.setPaymentRecipient(alice);
        vm.expectRevert(err);
        sale.pause();
        vm.expectRevert(err);
        sale.unpause();
        vm.expectRevert(err);
        sale.withdrawUnsold(alice, 1);
        vm.expectRevert(err);
        sale.rescueTokens(IERC20(address(busd)), alice, 1);
        vm.expectRevert(err);
        sale.renounceOwnership();
        vm.expectRevert(err);
        sale.transferOwnership(alice);
        vm.stopPrank();
    }

    function test_TwoStepOwnershipAndNoRenounce() public {
        address multisig = makeAddr("multisig");
        vm.prank(owner);
        sale.transferOwnership(multisig);
        assertEq(sale.owner(), owner, "not transferred until accepted");
        vm.prank(multisig);
        sale.acceptOwnership();
        assertEq(sale.owner(), multisig);

        vm.prank(multisig);
        vm.expectRevert(Sale.RenounceDisabled.selector);
        sale.renounceOwnership();
    }

    // ------------------------------------------------------------------ invariant-style fuzz

    function testFuzz_BuyAccounting(uint256 amount, uint256 price) public {
        amount = bound(amount, 1, STOCK);
        price = bound(price, 1, 1e24);
        Sale s = new Sale(IERC20(address(plant)), IERC20(address(busd)), owner, treasury, price, 0, 0, 0);
        plant.mint(address(s), STOCK);
        vm.prank(owner);
        s.unpause();
        uint256 cost = s.quote(amount);
        busd.mint(alice, cost);
        uint256 treasuryBefore = busd.balanceOf(treasury);
        uint256 aliceBusdBefore = busd.balanceOf(alice);
        vm.startPrank(alice);
        busd.approve(address(s), cost);
        s.buy(amount);
        vm.stopPrank();
        assertEq(busd.balanceOf(treasury) - treasuryBefore, cost);
        assertEq(aliceBusdBefore - busd.balanceOf(alice), cost);
        assertEq(plant.balanceOf(address(s)), STOCK - amount);
        assertEq(s.tokensRemaining() + s.totalSold(), STOCK);
        assertEq(busd.balanceOf(address(s)), 0);
    }
}
