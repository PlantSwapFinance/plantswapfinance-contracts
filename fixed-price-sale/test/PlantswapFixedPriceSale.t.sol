// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {PlantswapFixedPriceSale as Sale} from "../src/PlantswapFixedPriceSale.sol";
import {MockERC20, FeeOnTransferERC20, ReentrantERC20} from "./mocks/Mocks.sol";

contract PlantswapFixedPriceSaleTest is Test {
    MockERC20 plant;
    MockERC20 busd;
    MockERC20 usdt;
    MockERC20 usdc;
    Sale sale;

    address owner = makeAddr("owner");
    address foundation = makeAddr("foundation");
    address buyback = makeAddr("buyback");
    address operating = makeAddr("operating");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    uint256 constant PRICE = 0.02e18; // 0.02 USD per PLANT
    uint256 constant MIN_PRICE = 0.01e18;
    uint256 constant MAX_INCREASE_BPS = 2_000; // +20% per change
    uint256 constant COOLDOWN = 1 hours;
    uint256 constant STOCK = 1_000_000e18;

    event Purchased(address indexed buyer, address indexed paymentToken, uint256 tokenAmount, uint256 paid);
    event PriceUpdated(uint256 oldPrice, uint256 newPrice);

    function setUp() public {
        vm.warp(1_700_000_000);
        plant = new MockERC20("PlantSwap", "PLANT", 18);
        busd = new MockERC20("Binance USD", "BUSD", 18);
        usdt = new MockERC20("Tether USD", "USDT", 18);
        usdc = new MockERC20("USD Coin", "USDC", 18);
        sale = new Sale(_config(IERC20(address(plant)), _tokens3(), PRICE, MAX_INCREASE_BPS, COOLDOWN));
        plant.mint(address(sale), STOCK);
        vm.prank(owner);
        sale.unpause();
        busd.mint(alice, 1_000_000e18);
        busd.mint(bob, 1_000_000e18);
        usdt.mint(alice, 1_000_000e18);
    }

    // ------------------------------------------------------------------ helpers

    function _tokens3() internal view returns (IERC20[] memory t) {
        t = new IERC20[](3);
        t[0] = IERC20(address(busd));
        t[1] = IERC20(address(usdt));
        t[2] = IERC20(address(usdc));
    }

    function _one(address token) internal pure returns (IERC20[] memory t) {
        t = new IERC20[](1);
        t[0] = IERC20(token);
    }

    function _split() internal view returns (Sale.Payee[] memory p) {
        p = new Sale.Payee[](3);
        p[0] = Sale.Payee(foundation, 4_500);
        p[1] = Sale.Payee(buyback, 4_500);
        p[2] = Sale.Payee(operating, 1_000);
    }

    function _config(IERC20 saleToken, IERC20[] memory payTokens, uint256 price, uint256 bps, uint256 cooldown)
        internal
        view
        returns (Sale.Config memory c)
    {
        c.saleToken = saleToken;
        c.owner = owner;
        c.price = price;
        c.maxPriceIncreaseBps = bps;
        c.priceIncreaseCooldown = cooldown;
        c.paymentTokens = payTokens;
        c.payees = _split();
    }

    /// Deploys an open, funded sale paying with `payToken` only, no price-change limits.
    function _simpleSale(address payToken, uint256 price) internal returns (Sale s) {
        s = new Sale(_config(IERC20(address(plant)), _one(payToken), price, 0, 0));
        plant.mint(address(s), STOCK);
        vm.prank(owner);
        s.unpause();
    }

    function _buy(address who, uint256 amount) internal returns (uint256 cost) {
        cost = sale.quote(amount);
        vm.startPrank(who);
        busd.approve(address(sale), cost);
        sale.buy(amount);
        vm.stopPrank();
    }

    function _received(MockERC20 token) internal view returns (uint256) {
        return token.balanceOf(foundation) + token.balanceOf(buyback) + token.balanceOf(operating);
    }

    // ------------------------------------------------------------------ deployment

    function test_InitialState() public {
        Sale fresh = new Sale(_config(IERC20(address(plant)), _tokens3(), PRICE, 0, 0));
        assertEq(address(fresh.saleToken()), address(plant));
        assertEq(address(fresh.paymentToken()), address(busd), "first token is the default");
        assertEq(fresh.price(), PRICE);
        assertEq(fresh.owner(), owner);
        assertTrue(fresh.paused(), "starts paused");
        assertFalse(fresh.saleOpen());
        assertEq(fresh.tokensRemaining(), 0);

        (IERC20[] memory tokens, bool[] memory enabled) = fresh.paymentTokens();
        assertEq(tokens.length, 3);
        assertEq(address(tokens[1]), address(usdt));
        assertTrue(enabled[0] && enabled[1] && enabled[2]);

        (address[] memory accounts, uint16[] memory bps) = fresh.payees();
        assertEq(accounts.length, 3);
        assertEq(accounts[0], foundation);
        assertEq(accounts[1], buyback);
        assertEq(accounts[2], operating);
        assertEq(bps[0], 4_500);
        assertEq(bps[1], 4_500);
        assertEq(bps[2], 1_000);
    }

    function test_ConstructorValidation() public {
        IERC20 p = IERC20(address(plant));
        Sale.Config memory c = _config(p, _tokens3(), PRICE, 0, 0);

        c.saleToken = IERC20(address(0));
        vm.expectRevert(Sale.ZeroAddress.selector);
        new Sale(c);
        c.saleToken = p;

        c.owner = address(0);
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new Sale(c);
        c.owner = owner;

        c.price = 0;
        vm.expectRevert(Sale.InvalidPrice.selector);
        new Sale(c);
        c.price = PRICE;

        c.minPrice = PRICE + 1;
        vm.expectRevert(abi.encodeWithSelector(Sale.PriceBelowMin.selector, PRICE, PRICE + 1));
        new Sale(c);
        c.minPrice = 0;

        c.paymentTokens = new IERC20[](0);
        vm.expectRevert(abi.encodeWithSelector(Sale.InvalidPaymentToken.selector, address(0)));
        new Sale(c);

        c.paymentTokens = _one(address(plant));
        vm.expectRevert(abi.encodeWithSelector(Sale.InvalidPaymentToken.selector, address(plant)));
        new Sale(c);

        IERC20[] memory dup = new IERC20[](2);
        dup[0] = IERC20(address(busd));
        dup[1] = IERC20(address(busd));
        c.paymentTokens = dup;
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenAlreadyListed.selector, address(busd)));
        new Sale(c);
        c.paymentTokens = _tokens3();

        c.payees = new Sale.Payee[](0);
        vm.expectRevert(Sale.InvalidPayees.selector);
        new Sale(c);

        MockERC20 sixDec = new MockERC20("Six", "SIX", 6);
        c = _config(IERC20(address(sixDec)), _tokens3(), PRICE, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(Sale.UnsupportedDecimals.selector, uint8(6)));
        new Sale(c);

        MockERC20 bigDec = new MockERC20("Big", "BIG", 24);
        c = _config(p, _one(address(bigDec)), PRICE, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(Sale.UnsupportedDecimals.selector, uint8(24)));
        new Sale(c);
    }

    // ------------------------------------------------------------------ quote / rounding

    function test_QuoteWholeTokens() public view {
        assertEq(sale.quote(1e18), PRICE);
        assertEq(sale.quote(1_000e18), 20e18);
        assertEq(sale.quoteIn(IERC20(address(usdt)), 1_000e18), 20e18);
    }

    function test_QuoteRoundsUp() public view {
        // 1 wei of PLANT costs 0.02 wei: rounds up to 1 wei.
        assertEq(sale.quote(1), 1);
        // 51 wei * 0.02 = 1.02 wei -> 2 wei
        assertEq(sale.quote(51), 2);
        // exact multiple, no rounding
        assertEq(sale.quote(50), 1);
    }

    function test_RevertWhen_QuoteUnlistedToken() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(other)));
        sale.quoteIn(IERC20(address(other)), 1e18);
    }

    function testFuzz_QuoteNeverShort(uint256 amount, uint256 price, uint8 decimals) public {
        amount = bound(amount, 1, 1e30);
        price = bound(price, 1, 1e30);
        decimals = uint8(bound(decimals, 0, 18));
        MockERC20 pay = new MockERC20("Pay", "PAY", decimals);
        Sale s = new Sale(_config(IERC20(address(plant)), _one(address(pay)), price, 0, 0));
        uint256 cost = s.quote(amount);
        // exact cost in payment base units is amount * price * 10^decimals / 1e36
        uint256 scale = 1e36 / 10 ** decimals;
        assertGe(cost * scale, amount * price, "never short");
        assertLt(cost * scale - amount * price, scale, "overpays by less than 1 base unit");
    }

    // ------------------------------------------------------------------ buy + split

    function test_BuySplitsPayment() public {
        uint256 amount = 1_000e18;
        uint256 cost = sale.quote(amount); // 20 BUSD
        vm.startPrank(alice);
        busd.approve(address(sale), cost);
        vm.expectEmit(true, true, false, true, address(sale));
        emit Purchased(alice, address(busd), amount, cost);
        sale.buy(amount);
        vm.stopPrank();

        assertEq(plant.balanceOf(alice), amount);
        assertEq(busd.balanceOf(foundation), 9e18, "45% foundation");
        assertEq(busd.balanceOf(buyback), 9e18, "45% buy back and burn");
        assertEq(busd.balanceOf(operating), 2e18, "10% operating expenses");
        assertEq(busd.balanceOf(address(sale)), 0, "payment is paid out, never held");
        assertEq(sale.tokensRemaining(), STOCK - amount);
        assertEq(sale.totalSold(), amount);
        assertEq(sale.purchased(alice), amount);
    }

    function test_SplitRemainderGoesToFirstPayee() public {
        // 501 wei of PLANT at 0.02 = 10.02 -> 11 wei; 45% = 4.95 -> 4, 10% = 1.1 -> 1; foundation gets 11 - 4 - 1 = 6
        _buy(alice, 501);
        assertEq(busd.balanceOf(buyback), 4);
        assertEq(busd.balanceOf(operating), 1);
        assertEq(busd.balanceOf(foundation), 6);
        assertEq(_received(busd), 11);
    }

    function test_BuyWithOtherStablecoin() public {
        uint256 cost = sale.quoteIn(IERC20(address(usdt)), 500e18);
        vm.startPrank(alice);
        usdt.approve(address(sale), cost);
        vm.expectEmit(true, true, false, true, address(sale));
        emit Purchased(alice, address(usdt), 500e18, cost);
        sale.buyWith(IERC20(address(usdt)), 500e18, cost);
        vm.stopPrank();
        assertEq(cost, 10e18);
        assertEq(plant.balanceOf(alice), 500e18);
        assertEq(_received(usdt), cost);
        assertEq(usdt.balanceOf(foundation), 4.5e18);
        assertEq(_received(busd), 0);
    }

    function test_RevertWhen_PaymentTokenNotAccepted() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        other.mint(alice, 100e18);
        vm.startPrank(alice);
        other.approve(address(sale), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(other)));
        sale.buyWith(IERC20(address(other)), 1e18, type(uint256).max);
        vm.stopPrank();
    }

    function test_DisabledPaymentToken() public {
        vm.prank(owner);
        sale.setPaymentTokenEnabled(IERC20(address(usdt)), false);
        (, bool[] memory enabled) = sale.paymentTokens();
        assertFalse(enabled[1]);
        assertTrue(sale.saleOpen(), "default token still accepted");

        vm.startPrank(alice);
        usdt.approve(address(sale), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(usdt)));
        sale.buyWith(IERC20(address(usdt)), 1e18, type(uint256).max);
        vm.stopPrank();

        // disabling the default token closes the default-token sale
        vm.prank(owner);
        sale.setPaymentTokenEnabled(IERC20(address(busd)), false);
        assertFalse(sale.saleOpen());
        vm.prank(alice);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(busd)));
        sale.buy(1e18);

        vm.prank(owner);
        sale.setPaymentTokenEnabled(IERC20(address(usdt)), true);
        vm.prank(owner);
        sale.setDefaultPaymentToken(IERC20(address(usdt)));
        assertTrue(sale.saleOpen());
        uint256 cost = sale.quote(1e18);
        vm.prank(alice);
        sale.buy(1e18);
        assertEq(_received(usdt), cost);
    }

    function test_SetDefaultPaymentTokenMustBeEnabled() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(other)));
        sale.setDefaultPaymentToken(IERC20(address(other)));
        sale.setPaymentTokenEnabled(IERC20(address(usdc)), false);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(usdc)));
        sale.setDefaultPaymentToken(IERC20(address(usdc)));
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenNotAccepted.selector, address(other)));
        sale.setPaymentTokenEnabled(IERC20(address(other)), true);
        vm.stopPrank();
    }

    function test_AddPaymentTokenLimits() public {
        vm.startPrank(owner);
        vm.expectRevert(abi.encodeWithSelector(Sale.PaymentTokenAlreadyListed.selector, address(usdt)));
        sale.addPaymentToken(IERC20(address(usdt)));
        vm.expectRevert(abi.encodeWithSelector(Sale.InvalidPaymentToken.selector, address(plant)));
        sale.addPaymentToken(IERC20(address(plant)));
        for (uint256 i; i < 7; ++i) {
            sale.addPaymentToken(IERC20(address(new MockERC20("S", "S", 18))));
        }
        MockERC20 eleventh = new MockERC20("S", "S", 18);
        vm.expectRevert(Sale.TooManyPaymentTokens.selector);
        sale.addPaymentToken(IERC20(address(eleventh)));
        vm.stopPrank();
    }

    function test_SetPayees() public {
        Sale.Payee[] memory p = new Sale.Payee[](2);
        p[0] = Sale.Payee(foundation, 7_000);
        p[1] = Sale.Payee(operating, 3_000);
        vm.prank(owner);
        sale.setPayees(p);
        _buy(alice, 1_000e18); // 20 BUSD
        assertEq(busd.balanceOf(foundation), 14e18);
        assertEq(busd.balanceOf(operating), 6e18);
        assertEq(busd.balanceOf(buyback), 0);

        vm.startPrank(owner);
        p[1].bps = 2_999; // sum != 10 000
        vm.expectRevert(Sale.InvalidPayees.selector);
        sale.setPayees(p);
        p[0].bps = 10_000;
        p[1].bps = 0; // zero share
        vm.expectRevert(Sale.InvalidPayees.selector);
        sale.setPayees(p);
        p[0].bps = 5_000;
        p[1] = Sale.Payee(address(0), 5_000);
        vm.expectRevert(Sale.ZeroAddress.selector);
        sale.setPayees(p);
        vm.expectRevert(Sale.InvalidPayees.selector);
        sale.setPayees(new Sale.Payee[](6));
        vm.stopPrank();
    }

    function test_BuyFractionalAmountChargesRoundedUpCost() public {
        _buy(alice, 51); // costs 1.02 wei -> 2 wei
        assertEq(_received(busd), 2);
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
        usdt.approve(address(sale), type(uint256).max);
        // the cap counts across payment tokens
        vm.expectRevert(abi.encodeWithSelector(Sale.ExceedsMaxPerWallet.selector, 51e18, 50e18));
        sale.buyWith(IERC20(address(usdt)), 51e18, type(uint256).max);
        sale.buy(50e18);
        vm.stopPrank();
        assertEq(sale.remainingForWallet(alice), 0);
        _buy(bob, 150e18); // other wallets are not affected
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
        IERC20 b = IERC20(address(busd));
        uint256 cost = sale.quote(100e18);
        vm.startPrank(alice);
        busd.approve(address(sale), type(uint256).max);
        vm.expectRevert(abi.encodeWithSelector(Sale.CostAboveMax.selector, cost, cost - 1));
        sale.buyWith(b, 100e18, cost - 1);
        sale.buyWith(b, 100e18, cost);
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
        vm.startPrank(alice);
        busd.approve(address(sale), type(uint256).max);
        usdt.approve(address(sale), type(uint256).max);
        vm.expectRevert(Sale.SaleClosed.selector);
        sale.buy(1e18);
        vm.expectRevert(Sale.SaleClosed.selector);
        sale.buyWith(IERC20(address(usdt)), 1e18, type(uint256).max);
        vm.stopPrank();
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
        sale.setPrice(0.0205e18); // a decrease is still allowed during the cooldown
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
        Sale s = _simpleSale(address(busd), PRICE);
        vm.startPrank(owner);
        s.setPrice(PRICE * 10);
        s.setPrice(PRICE * 100);
        vm.stopPrank();
        assertEq(s.price(), PRICE * 100);
    }

    // ------------------------------------------------------------------ non-18 decimal payment token

    function test_SixDecimalPaymentToken() public {
        MockERC20 usdc6 = new MockERC20("USD Coin", "USDC", 6);
        vm.prank(owner);
        sale.addPaymentToken(IERC20(address(usdc6)));
        IERC20 u = IERC20(address(usdc6));

        // 0.02 USD per PLANT = 20_000 base units of a 6-decimal stablecoin
        assertEq(sale.quoteIn(u, 1e18), 20_000);
        assertEq(sale.quoteIn(u, 1_000e18), 20e6);
        assertEq(sale.quoteIn(u, 1), 1, "dust rounds up to 1 base unit");
        assertEq(sale.quoteIn(u, 0.5e18), 10_000);

        usdc6.mint(alice, 100e6);
        vm.startPrank(alice);
        usdc6.approve(address(sale), 20e6);
        sale.buyWith(u, 1_000e18, 20e6);
        vm.stopPrank();
        assertEq(usdc6.balanceOf(foundation), 9e6);
        assertEq(usdc6.balanceOf(buyback), 9e6);
        assertEq(usdc6.balanceOf(operating), 2e6);
        assertEq(plant.balanceOf(alice), 1_000e18);
    }

    // ------------------------------------------------------------------ fee-on-transfer

    function test_RevertWhen_FeeOnTransferPaymentToken() public {
        FeeOnTransferERC20 fot = new FeeOnTransferERC20(18);
        Sale s = _simpleSale(address(fot), PRICE);
        fot.mint(alice, 1_000e18);
        vm.startPrank(alice);
        fot.approve(address(s), type(uint256).max);
        vm.expectRevert(Sale.TransferAmountMismatch.selector);
        s.buy(100e18);
        vm.stopPrank();
    }

    function test_RevertWhen_FeeOnTransferSaleToken() public {
        FeeOnTransferERC20 fot = new FeeOnTransferERC20(18);
        Sale s = new Sale(_config(IERC20(address(fot)), _one(address(busd)), PRICE, 0, 0));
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
        Sale s = _simpleSale(address(evil), PRICE);
        evil.mint(alice, 1_000e18);
        evil.arm(address(s), 1e18);
        vm.startPrank(alice);
        evil.approve(address(s), type(uint256).max);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        s.buy(100e18);
        vm.stopPrank();
    }

    // ------------------------------------------------------------------ admin + access control

    function test_WithdrawUnsold() public {
        vm.prank(owner);
        sale.withdrawUnsold(foundation, 400_000e18);
        assertEq(plant.balanceOf(foundation), 400_000e18);
        assertEq(sale.tokensRemaining(), STOCK - 400_000e18);
        vm.prank(owner);
        vm.expectRevert(Sale.ZeroAddress.selector);
        sale.withdrawUnsold(address(0), 1);
    }

    function test_RescueTokens() public {
        MockERC20 other = new MockERC20("Other", "OTH", 18);
        other.mint(address(sale), 5e18);
        busd.mint(address(sale), 3e18); // sent by mistake
        vm.startPrank(owner);
        sale.rescueTokens(IERC20(address(other)), foundation, 5e18);
        sale.rescueTokens(IERC20(address(busd)), foundation, 3e18);
        vm.expectRevert(Sale.UseWithdrawUnsold.selector);
        sale.rescueTokens(IERC20(address(plant)), foundation, 1);
        vm.expectRevert(Sale.ZeroAddress.selector);
        sale.rescueTokens(IERC20(address(busd)), address(0), 1);
        vm.stopPrank();
        assertEq(other.balanceOf(foundation), 5e18);
        assertEq(busd.balanceOf(foundation), 3e18);
    }

    function test_OnlyOwner() public {
        bytes memory err = abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, alice);
        IERC20 b = IERC20(address(busd));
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
        sale.addPaymentToken(b);
        vm.expectRevert(err);
        sale.setPaymentTokenEnabled(b, false);
        vm.expectRevert(err);
        sale.setDefaultPaymentToken(b);
        vm.expectRevert(err);
        sale.setPayees(_split());
        vm.expectRevert(err);
        sale.pause();
        vm.expectRevert(err);
        sale.unpause();
        vm.expectRevert(err);
        sale.withdrawUnsold(alice, 1);
        vm.expectRevert(err);
        sale.rescueTokens(b, alice, 1);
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

    // ------------------------------------------------------------------ fuzz

    function testFuzz_BuyAccounting(uint256 amount, uint256 price, uint16 bpsA, uint16 bpsB) public {
        amount = bound(amount, 1, STOCK);
        price = bound(price, 1, 1e24);
        bpsA = uint16(bound(bpsA, 1, 9_998));
        bpsB = uint16(bound(bpsB, 1, 9_999 - bpsA));
        Sale s = _simpleSale(address(busd), price);
        Sale.Payee[] memory p = new Sale.Payee[](3);
        p[0] = Sale.Payee(foundation, uint16(10_000 - bpsA - bpsB));
        p[1] = Sale.Payee(buyback, bpsA);
        p[2] = Sale.Payee(operating, bpsB);
        vm.prank(owner);
        s.setPayees(p);

        uint256 cost = s.quote(amount);
        busd.mint(alice, cost);
        uint256 aliceBefore = busd.balanceOf(alice);
        vm.startPrank(alice);
        busd.approve(address(s), cost);
        s.buy(amount);
        vm.stopPrank();

        assertEq(_received(busd), cost, "payees get exactly the cost");
        assertEq(busd.balanceOf(buyback), (cost * bpsA) / 10_000);
        assertEq(busd.balanceOf(operating), (cost * bpsB) / 10_000);
        assertEq(aliceBefore - busd.balanceOf(alice), cost);
        assertEq(plant.balanceOf(address(s)), STOCK - amount);
        assertEq(s.tokensRemaining() + s.totalSold(), STOCK);
        assertEq(busd.balanceOf(address(s)), 0);
    }
}
