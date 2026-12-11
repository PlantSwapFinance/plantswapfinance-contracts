// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/**
 * @title PlantswapFixedPriceSale
 * @notice Sells tokens the PlantSwap foundation collects (its share of pool rewards) at a fixed USD price set by the
 * owner, instead of selling them into the liquidity pools. Buyers get zero slippage and, usually, a discount.
 * Buyers pay with any accepted USD stablecoin (e.g. BUSD, USDT, USDC). Each payment is split between payees
 * (e.g. 45% foundation, 45% buy-back-and-burn wallet, 10% operating expenses) in the same transaction.
 *
 * @dev Design notes:
 * - `price` is in USD with 18 decimals per 1 whole sale token. Every accepted stablecoin counts as exactly 1 USD.
 *   There is no oracle, by design: if a stablecoin depegs, the owner disables it.
 * - `saleToken` is immutable. The owner manages the stablecoin allowlist: a buyer chooses which stablecoin to pay
 *   with, so a bad allowlist entry can only shortchange the foundation, never a buyer.
 * - The contract holds sale tokens only. Payments are pulled and paid out to the payees within the same `buy`.
 * - Fee-on-transfer and rebasing tokens are not supported: `buy` checks balance deltas and reverts.
 * - The sale token must have 18 decimals. Payment tokens can have 0 to 18 decimals.
 * - `buy`, `quote` and `paymentToken` use the default payment token; `buyWith` and `quoteIn` take any accepted one.
 * - The contract starts paused. The owner funds it with sale tokens, then calls `unpause`.
 */
contract PlantswapFixedPriceSale is Ownable2Step, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice One whole sale token (the sale token has 18 decimals).
    uint256 public constant ONE_TOKEN = 1e18;
    /// @notice Basis points denominator.
    uint256 public constant BPS = 10_000;
    /// @notice Maximum number of payment tokens ever listed.
    uint256 public constant MAX_PAYMENT_TOKENS = 10;
    /// @notice Maximum number of payees.
    uint256 public constant MAX_PAYEES = 5;

    struct PaymentTokenInfo {
        bool listed;
        bool enabled;
        uint8 decimals;
    }

    struct Payee {
        address account;
        uint16 bps;
    }

    /// @notice Initial settings.
    struct Config {
        IERC20 saleToken;
        address owner;
        /// USD (18 decimals) per 1 whole sale token.
        uint256 price;
        /// Price floor, 0 = none.
        uint256 minPrice;
        /// Largest price increase per `setPrice` call, in bps. 0 = no limit.
        uint256 maxPriceIncreaseBps;
        /// Minimum seconds between two price increases.
        uint256 priceIncreaseCooldown;
        /// Accepted stablecoins; the first one is the default.
        IERC20[] paymentTokens;
        /// Payees and their share in bps (sum 10 000); the first one receives the rounding remainder.
        Payee[] payees;
    }

    /// @notice Token being sold (e.g. PLANT).
    IERC20 public immutable saleToken;
    /// @notice Largest price increase allowed by one `setPrice` call, in basis points. 0 = no limit.
    uint256 public immutable maxPriceIncreaseBps;
    /// @notice Minimum time between two price increases, in seconds. Price decreases are never delayed.
    uint256 public immutable priceIncreaseCooldown;

    /// @notice USD (18 decimals) per 1 whole sale token.
    uint256 public price;
    /// @notice Floor under `price`, guards against a fat-fingered price. 0 = no floor.
    uint256 public minPrice;
    /// @notice Maximum sale tokens per buy. 0 = no limit.
    uint256 public maxPerPurchase;
    /// @notice Maximum sale tokens one address can buy over the whole sale. 0 = no limit.
    /// @dev Only slows down whales and bots: one person can use many addresses.
    uint256 public maxPerWallet;
    /// @notice Maximum sale tokens sold over the life of the contract. 0 = no cap (limited by the balance only).
    uint256 public saleCap;
    /// @notice Sale tokens sold so far.
    uint256 public totalSold;
    /// @notice Sale opens at this timestamp. 0 = no start restriction.
    uint64 public startTime;
    /// @notice Sale closes at this timestamp (exclusive). 0 = no end.
    uint64 public endTime;
    /// @notice Timestamp of the last price increase.
    uint64 public lastPriceIncrease;
    /// @notice Default payment token, used by `buy` and `quote`.
    IERC20 public paymentToken;
    /// @notice Listing status and decimals of each payment token.
    mapping(IERC20 token => PaymentTokenInfo info) public paymentTokenInfo;
    /// @notice Sale tokens bought by each address.
    mapping(address buyer => uint256 amount) public purchased;

    IERC20[] private _paymentTokens;
    Payee[] private _payees;

    event Purchased(address indexed buyer, address indexed paymentToken, uint256 tokenAmount, uint256 paid);
    event PriceUpdated(uint256 oldPrice, uint256 newPrice);
    event MinPriceUpdated(uint256 minPrice);
    event MaxPerPurchaseUpdated(uint256 maxPerPurchase);
    event MaxPerWalletUpdated(uint256 maxPerWallet);
    event SaleCapUpdated(uint256 saleCap);
    event SaleWindowUpdated(uint64 startTime, uint64 endTime);
    event PaymentTokenAdded(address indexed token, uint8 decimals);
    event PaymentTokenEnabled(address indexed token, bool enabled);
    event DefaultPaymentTokenUpdated(address indexed token);
    event PayeesUpdated(address[] accounts, uint16[] bps);
    event UnsoldWithdrawn(address indexed to, uint256 amount);
    event TokensRescued(address indexed token, address indexed to, uint256 amount);

    error ZeroAddress();
    error UnsupportedDecimals(uint8 decimals);
    error InvalidPrice();
    error PriceBelowMin(uint256 price, uint256 minPrice);
    error PriceIncreaseTooLarge(uint256 newPrice, uint256 maxAllowed);
    error PriceIncreaseTooSoon(uint256 availableAt);
    error InvalidWindow();
    error InvalidPaymentToken(address token);
    error PaymentTokenAlreadyListed(address token);
    error TooManyPaymentTokens();
    error PaymentTokenNotAccepted(address token);
    error InvalidPayees();
    error SaleClosed();
    error ZeroAmount();
    error ExceedsMaxPerPurchase(uint256 amount, uint256 maxPerPurchase);
    error ExceedsMaxPerWallet(uint256 amount, uint256 remainingForWallet);
    error InsufficientTokens(uint256 amount, uint256 remaining);
    error CostAboveMax(uint256 cost, uint256 maxCost);
    error TransferAmountMismatch();
    error UseWithdrawUnsold();
    error RenounceDisabled();

    constructor(Config memory config) Ownable(config.owner) {
        if (address(config.saleToken) == address(0)) revert ZeroAddress();
        uint8 decimals = IERC20Metadata(address(config.saleToken)).decimals();
        if (decimals != 18) revert UnsupportedDecimals(decimals);
        if (config.price == 0) revert InvalidPrice();
        if (config.price < config.minPrice) revert PriceBelowMin(config.price, config.minPrice);
        if (config.paymentTokens.length == 0) revert InvalidPaymentToken(address(0));

        saleToken = config.saleToken;
        maxPriceIncreaseBps = config.maxPriceIncreaseBps;
        priceIncreaseCooldown = config.priceIncreaseCooldown;
        price = config.price;
        minPrice = config.minPrice;
        emit PriceUpdated(0, config.price);
        emit MinPriceUpdated(config.minPrice);

        for (uint256 i; i < config.paymentTokens.length; ++i) {
            _addPaymentToken(config.paymentTokens[i]);
        }
        paymentToken = config.paymentTokens[0];
        emit DefaultPaymentTokenUpdated(address(config.paymentTokens[0]));

        _setPayees(config.payees);

        // Nothing can be bought until the owner has funded the sale and opened it.
        _pause();
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Views
    // ---------------------------------------------------------------------------------------------------------------

    /// @notice Sale tokens the contract can still sell: its balance, limited by the remaining `saleCap`.
    function tokensRemaining() public view returns (uint256) {
        uint256 balance = saleToken.balanceOf(address(this));
        if (saleCap == 0) return balance;
        uint256 capLeft = saleCap > totalSold ? saleCap - totalSold : 0;
        return Math.min(balance, capLeft);
    }

    /// @notice True when a purchase with the default payment token can go through: not paused, inside the sale
    /// window, not sold out and the default payment token enabled.
    function saleOpen() external view returns (bool) {
        return _isOpen() && paymentTokenInfo[paymentToken].enabled;
    }

    /// @notice Exact cost of `tokenAmount` sale tokens in the default payment token, rounded up.
    function quote(uint256 tokenAmount) external view returns (uint256) {
        return quoteIn(paymentToken, tokenAmount);
    }

    /// @notice Exact cost of `tokenAmount` sale tokens in `token` base units, rounded up.
    function quoteIn(IERC20 token, uint256 tokenAmount) public view returns (uint256) {
        PaymentTokenInfo memory info = paymentTokenInfo[token];
        if (!info.listed) revert PaymentTokenNotAccepted(address(token));
        // tokenAmount (1e18) * price (USD 1e18) / 1e36 * 10^decimals
        return Math.mulDiv(tokenAmount, price, ONE_TOKEN * 10 ** (18 - info.decimals), Math.Rounding.Ceil);
    }

    /// @notice Sale tokens `buyer` can still buy under `maxPerWallet` (type(uint256).max when there is no limit).
    function remainingForWallet(address buyer) public view returns (uint256) {
        if (maxPerWallet == 0) return type(uint256).max;
        uint256 bought = purchased[buyer];
        return maxPerWallet > bought ? maxPerWallet - bought : 0;
    }

    /// @notice Every listed payment token and whether it is accepted now.
    function paymentTokens() external view returns (IERC20[] memory tokens, bool[] memory enabled) {
        tokens = _paymentTokens;
        enabled = new bool[](tokens.length);
        for (uint256 i; i < tokens.length; ++i) {
            enabled[i] = paymentTokenInfo[tokens[i]].enabled;
        }
    }

    /// @notice Where payments go and each share in bps. The first payee receives the rounding remainder.
    function payees() external view returns (address[] memory accounts, uint16[] memory bps) {
        uint256 n = _payees.length;
        accounts = new address[](n);
        bps = new uint16[](n);
        for (uint256 i; i < n; ++i) {
            accounts[i] = _payees[i].account;
            bps[i] = _payees[i].bps;
        }
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Buy
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * @notice Buys `tokenAmount` sale tokens for `quote(tokenAmount)` of the default payment token.
     * @dev Approve exactly the quote: if the price goes up before the transaction is mined, the transfer fails
     * instead of charging more. `buyWith` makes that limit explicit.
     */
    function buy(uint256 tokenAmount) external nonReentrant {
        _buy(paymentToken, tokenAmount, type(uint256).max);
    }

    /// @notice Buys `tokenAmount` sale tokens paying with `token`, reverting if the cost is above `maxCost`.
    function buyWith(IERC20 token, uint256 tokenAmount, uint256 maxCost) external nonReentrant {
        _buy(token, tokenAmount, maxCost);
    }

    function _buy(IERC20 token, uint256 tokenAmount, uint256 maxCost) private {
        if (!_isOpenWindow()) revert SaleClosed();
        if (!paymentTokenInfo[token].enabled) revert PaymentTokenNotAccepted(address(token));
        if (tokenAmount == 0) revert ZeroAmount();
        if (maxPerPurchase != 0 && tokenAmount > maxPerPurchase) {
            revert ExceedsMaxPerPurchase(tokenAmount, maxPerPurchase);
        }
        uint256 remaining = tokensRemaining();
        if (tokenAmount > remaining) revert InsufficientTokens(tokenAmount, remaining);
        uint256 walletLeft = remainingForWallet(msg.sender);
        if (tokenAmount > walletLeft) revert ExceedsMaxPerWallet(tokenAmount, walletLeft);

        uint256 cost = quoteIn(token, tokenAmount);
        if (cost > maxCost) revert CostAboveMax(cost, maxCost);

        // Effects
        totalSold += tokenAmount;
        purchased[msg.sender] += tokenAmount;

        // Interactions: pull the payment, pay it out to the payees, send the sale tokens.
        uint256 before = token.balanceOf(address(this));
        token.safeTransferFrom(msg.sender, address(this), cost);
        if (token.balanceOf(address(this)) - before != cost) revert TransferAmountMismatch();
        _payOut(token, cost);

        uint256 buyerBefore = saleToken.balanceOf(msg.sender);
        saleToken.safeTransfer(msg.sender, tokenAmount);
        if (saleToken.balanceOf(msg.sender) - buyerBefore != tokenAmount) revert TransferAmountMismatch();

        emit Purchased(msg.sender, address(token), tokenAmount, cost);
    }

    /// @dev Splits `amount` between the payees by bps; the first payee gets what rounding leaves.
    function _payOut(IERC20 token, uint256 amount) private {
        uint256 n = _payees.length;
        uint256 left = amount;
        for (uint256 i = 1; i < n; ++i) {
            uint256 share = (amount * _payees[i].bps) / BPS;
            if (share != 0) {
                left -= share;
                token.safeTransfer(_payees[i].account, share);
            }
        }
        if (left != 0) token.safeTransfer(_payees[0].account, left);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * @notice Sets the price, in USD (18 decimals) per 1 whole sale token.
     * @dev Decreases apply at once. Increases are limited to `maxPriceIncreaseBps` per call and one per
     * `priceIncreaseCooldown`, so buyers cannot be surprised by a sudden jump; pause the sale to stop it at once.
     */
    function setPrice(uint256 newPrice) external onlyOwner {
        if (newPrice == 0) revert InvalidPrice();
        if (newPrice < minPrice) revert PriceBelowMin(newPrice, minPrice);
        uint256 oldPrice = price;
        if (newPrice > oldPrice) {
            uint256 availableAt = uint256(lastPriceIncrease) + priceIncreaseCooldown;
            if (lastPriceIncrease != 0 && block.timestamp < availableAt) revert PriceIncreaseTooSoon(availableAt);
            if (maxPriceIncreaseBps != 0) {
                uint256 maxAllowed = Math.mulDiv(oldPrice, BPS + maxPriceIncreaseBps, BPS);
                if (newPrice > maxAllowed) revert PriceIncreaseTooLarge(newPrice, maxAllowed);
            }
            lastPriceIncrease = uint64(block.timestamp);
        }
        price = newPrice;
        emit PriceUpdated(oldPrice, newPrice);
    }

    /// @notice Sets the price floor (0 = none). Must not be above the current price.
    function setMinPrice(uint256 newMinPrice) external onlyOwner {
        if (newMinPrice > price) revert PriceBelowMin(price, newMinPrice);
        minPrice = newMinPrice;
        emit MinPriceUpdated(newMinPrice);
    }

    /// @notice Sets the maximum sale tokens per buy (0 = no limit).
    function setMaxPerPurchase(uint256 newMaxPerPurchase) external onlyOwner {
        maxPerPurchase = newMaxPerPurchase;
        emit MaxPerPurchaseUpdated(newMaxPerPurchase);
    }

    /// @notice Sets the maximum sale tokens per address over the whole sale (0 = no limit).
    function setMaxPerWallet(uint256 newMaxPerWallet) external onlyOwner {
        maxPerWallet = newMaxPerWallet;
        emit MaxPerWalletUpdated(newMaxPerWallet);
    }

    /// @notice Sets the lifetime cap on sale tokens sold (0 = no cap). A cap at or below `totalSold` ends the sale.
    function setSaleCap(uint256 newSaleCap) external onlyOwner {
        saleCap = newSaleCap;
        emit SaleCapUpdated(newSaleCap);
    }

    /// @notice Sets the sale window. 0 for `start` = open now, 0 for `end` = no end.
    function setSaleWindow(uint64 start, uint64 end) external onlyOwner {
        if (end != 0 && end <= start) revert InvalidWindow();
        startTime = start;
        endTime = end;
        emit SaleWindowUpdated(start, end);
    }

    /// @notice Accepts a new USD stablecoin as payment. Only add tokens worth 1 USD, without transfer fees.
    function addPaymentToken(IERC20 token) external onlyOwner {
        _addPaymentToken(token);
    }

    /// @notice Turns a listed payment token on or off (e.g. off when it depegs).
    function setPaymentTokenEnabled(IERC20 token, bool enabled) external onlyOwner {
        if (!paymentTokenInfo[token].listed) revert PaymentTokenNotAccepted(address(token));
        paymentTokenInfo[token].enabled = enabled;
        emit PaymentTokenEnabled(address(token), enabled);
    }

    /// @notice Sets the payment token used by `buy` and `quote`. It must be enabled.
    function setDefaultPaymentToken(IERC20 token) external onlyOwner {
        if (!paymentTokenInfo[token].enabled) revert PaymentTokenNotAccepted(address(token));
        paymentToken = token;
        emit DefaultPaymentTokenUpdated(address(token));
    }

    /// @notice Sets where payments go. Shares are in bps and must sum to 10 000; the first payee also receives
    /// the rounding remainder.
    function setPayees(Payee[] calldata newPayees) external onlyOwner {
        _setPayees(newPayees);
    }

    /// @notice Stops all purchases.
    function pause() external onlyOwner {
        _pause();
    }

    /// @notice Resumes purchases.
    function unpause() external onlyOwner {
        _unpause();
    }

    /// @notice Takes unsold sale tokens back.
    function withdrawUnsold(address to, uint256 amount) external onlyOwner {
        if (to == address(0)) revert ZeroAddress();
        saleToken.safeTransfer(to, amount);
        emit UnsoldWithdrawn(to, amount);
    }

    /// @notice Recovers any token sent here by mistake. The sale token goes through `withdrawUnsold`.
    /// @dev Payments never stay in the contract after a buy, so nothing here can move buyer funds.
    function rescueTokens(IERC20 token, address to, uint256 amount) external onlyOwner {
        if (token == saleToken) revert UseWithdrawUnsold();
        if (to == address(0)) revert ZeroAddress();
        token.safeTransfer(to, amount);
        emit TokensRescued(address(token), to, amount);
    }

    /// @notice Disabled: an ownerless sale could never be paused or emptied.
    function renounceOwnership() public view override onlyOwner {
        revert RenounceDisabled();
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Internal
    // ---------------------------------------------------------------------------------------------------------------

    function _addPaymentToken(IERC20 token) private {
        if (address(token) == address(0) || token == saleToken) revert InvalidPaymentToken(address(token));
        if (paymentTokenInfo[token].listed) revert PaymentTokenAlreadyListed(address(token));
        if (_paymentTokens.length >= MAX_PAYMENT_TOKENS) revert TooManyPaymentTokens();
        uint8 decimals = IERC20Metadata(address(token)).decimals();
        if (decimals > 18) revert UnsupportedDecimals(decimals);
        paymentTokenInfo[token] = PaymentTokenInfo({listed: true, enabled: true, decimals: decimals});
        _paymentTokens.push(token);
        emit PaymentTokenAdded(address(token), decimals);
        emit PaymentTokenEnabled(address(token), true);
    }

    function _setPayees(Payee[] memory newPayees) private {
        uint256 n = newPayees.length;
        if (n == 0 || n > MAX_PAYEES) revert InvalidPayees();
        delete _payees;
        address[] memory accounts = new address[](n);
        uint16[] memory shares = new uint16[](n);
        uint256 total;
        for (uint256 i; i < n; ++i) {
            if (newPayees[i].account == address(0)) revert ZeroAddress();
            if (newPayees[i].bps == 0) revert InvalidPayees();
            total += newPayees[i].bps;
            _payees.push(newPayees[i]);
            accounts[i] = newPayees[i].account;
            shares[i] = newPayees[i].bps;
        }
        if (total != BPS) revert InvalidPayees();
        emit PayeesUpdated(accounts, shares);
    }

    function _isOpen() private view returns (bool) {
        return _isOpenWindow() && tokensRemaining() > 0;
    }

    function _isOpenWindow() private view returns (bool) {
        if (paused()) return false;
        if (startTime != 0 && block.timestamp < startTime) return false;
        if (endTime != 0 && block.timestamp >= endTime) return false;
        return true;
    }
}
