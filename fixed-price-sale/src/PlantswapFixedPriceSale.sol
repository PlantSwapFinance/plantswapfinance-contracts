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
 * @notice Sells tokens the PlantSwap foundation collects (its share of pool rewards) at a fixed price set by the
 * owner, instead of selling them into the liquidity pools. Buyers get zero slippage and, usually, a discount.
 *
 * @dev Design notes:
 * - `saleToken` and `paymentToken` are immutable. To accept another stablecoin, deploy another sale.
 * - The price is set by the owner. There is no oracle, by design.
 * - The contract holds sale tokens only. Payment goes straight from the buyer to `paymentRecipient` during `buy`,
 *   so the contract never holds buyer funds.
 * - Fee-on-transfer and rebasing tokens are not supported: `buy` checks balance deltas and reverts if the buyer
 *   or the recipient does not receive the exact amount.
 * - The sale token must have 18 decimals (`price` is quoted per 1e18 base units). The payment token can have any
 *   number of decimals: `price` is in payment token base units.
 * - The contract starts paused. The owner funds it with sale tokens, then calls `unpause`.
 */
contract PlantswapFixedPriceSale is Ownable2Step, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    /// @notice One whole sale token (the sale token has 18 decimals).
    uint256 public constant ONE_TOKEN = 1e18;
    /// @notice Basis points denominator.
    uint256 public constant BPS = 10_000;

    /// @notice Token being sold (e.g. PLANT).
    IERC20 public immutable saleToken;
    /// @notice Token received as payment (e.g. BUSD).
    IERC20 public immutable paymentToken;
    /// @notice Largest price increase allowed by one `setPrice` call, in basis points. 0 = no limit.
    uint256 public immutable maxPriceIncreaseBps;
    /// @notice Minimum time between two price increases, in seconds. Price decreases are never delayed.
    uint256 public immutable priceIncreaseCooldown;

    /// @notice Payment token base units per 1 whole sale token.
    uint256 public price;
    /// @notice Floor under `price`, guards against a fat-fingered or malicious price. 0 = no floor.
    uint256 public minPrice;
    /// @notice Maximum sale tokens per `buy` call. 0 = no limit.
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
    /// @notice Address receiving the payment tokens (the foundation treasury).
    address public paymentRecipient;
    /// @notice Sale tokens bought by each address.
    mapping(address buyer => uint256 amount) public purchased;

    /// @notice Emitted on every purchase.
    event Purchased(address indexed buyer, uint256 tokenAmount, uint256 paid);
    event PriceUpdated(uint256 oldPrice, uint256 newPrice);
    event MinPriceUpdated(uint256 minPrice);
    event MaxPerPurchaseUpdated(uint256 maxPerPurchase);
    event MaxPerWalletUpdated(uint256 maxPerWallet);
    event SaleCapUpdated(uint256 saleCap);
    event SaleWindowUpdated(uint64 startTime, uint64 endTime);
    event PaymentRecipientUpdated(address indexed paymentRecipient);
    event UnsoldWithdrawn(address indexed to, uint256 amount);
    event TokensRescued(address indexed token, address indexed to, uint256 amount);

    error ZeroAddress();
    error SameToken();
    error UnsupportedDecimals(uint8 decimals);
    error InvalidPrice();
    error PriceBelowMin(uint256 price, uint256 minPrice);
    error PriceIncreaseTooLarge(uint256 newPrice, uint256 maxAllowed);
    error PriceIncreaseTooSoon(uint256 availableAt);
    error InvalidWindow();
    error SaleClosed();
    error ZeroAmount();
    error ExceedsMaxPerPurchase(uint256 amount, uint256 maxPerPurchase);
    error ExceedsMaxPerWallet(uint256 amount, uint256 remainingForWallet);
    error InsufficientTokens(uint256 amount, uint256 remaining);
    error CostAboveMax(uint256 cost, uint256 maxCost);
    error TransferAmountMismatch();
    error UseWithdrawUnsold();
    error RenounceDisabled();

    /**
     * @param saleToken_ Token to sell, must have 18 decimals.
     * @param paymentToken_ Stablecoin to receive.
     * @param owner_ Admin, should be the foundation multisig.
     * @param paymentRecipient_ Receives the payment tokens.
     * @param price_ Initial price, in payment token base units per 1 whole sale token.
     * @param minPrice_ Initial price floor (0 = none).
     * @param maxPriceIncreaseBps_ Largest price increase per `setPrice` call, in bps (0 = no limit).
     * @param priceIncreaseCooldown_ Minimum seconds between two price increases (0 = none).
     */
    constructor(
        IERC20 saleToken_,
        IERC20 paymentToken_,
        address owner_,
        address paymentRecipient_,
        uint256 price_,
        uint256 minPrice_,
        uint256 maxPriceIncreaseBps_,
        uint256 priceIncreaseCooldown_
    ) Ownable(owner_) {
        if (address(saleToken_) == address(0) || address(paymentToken_) == address(0)) {
            revert ZeroAddress();
        }
        if (paymentRecipient_ == address(0)) revert ZeroAddress();
        if (address(saleToken_) == address(paymentToken_)) revert SameToken();
        uint8 decimals = IERC20Metadata(address(saleToken_)).decimals();
        if (decimals != 18) revert UnsupportedDecimals(decimals);
        if (price_ == 0) revert InvalidPrice();
        if (price_ < minPrice_) revert PriceBelowMin(price_, minPrice_);

        saleToken = saleToken_;
        paymentToken = paymentToken_;
        maxPriceIncreaseBps = maxPriceIncreaseBps_;
        priceIncreaseCooldown = priceIncreaseCooldown_;
        price = price_;
        minPrice = minPrice_;
        paymentRecipient = paymentRecipient_;

        emit PriceUpdated(0, price_);
        emit MinPriceUpdated(minPrice_);
        emit PaymentRecipientUpdated(paymentRecipient_);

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

    /// @notice True when a purchase can go through: not paused, inside the sale window and not sold out.
    function saleOpen() public view returns (bool) {
        return !paused() && _inWindow() && tokensRemaining() > 0;
    }

    /// @notice Exact payment token cost of `tokenAmount` sale tokens, rounded up.
    function quote(uint256 tokenAmount) public view returns (uint256) {
        return Math.mulDiv(tokenAmount, price, ONE_TOKEN, Math.Rounding.Ceil);
    }

    /// @notice Sale tokens `buyer` can still buy under `maxPerWallet` (type(uint256).max when there is no limit).
    function remainingForWallet(address buyer) public view returns (uint256) {
        if (maxPerWallet == 0) return type(uint256).max;
        uint256 bought = purchased[buyer];
        return maxPerWallet > bought ? maxPerWallet - bought : 0;
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Buy
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * @notice Buys `tokenAmount` sale tokens for `quote(tokenAmount)` payment tokens.
     * @dev Approve the sale for exactly `quote(tokenAmount)`: if the price goes up before the transaction is mined,
     * the transfer fails instead of charging more. `buyWithMaxCost` makes that limit explicit.
     */
    function buy(uint256 tokenAmount) external nonReentrant {
        _buy(tokenAmount, type(uint256).max);
    }

    /// @notice Same as `buy`, but reverts if the cost is above `maxCost`.
    function buyWithMaxCost(uint256 tokenAmount, uint256 maxCost) external nonReentrant {
        _buy(tokenAmount, maxCost);
    }

    function _buy(uint256 tokenAmount, uint256 maxCost) private {
        if (paused() || !_inWindow()) revert SaleClosed();
        if (tokenAmount == 0) revert ZeroAmount();
        if (maxPerPurchase != 0 && tokenAmount > maxPerPurchase) {
            revert ExceedsMaxPerPurchase(tokenAmount, maxPerPurchase);
        }
        uint256 remaining = tokensRemaining();
        if (tokenAmount > remaining) revert InsufficientTokens(tokenAmount, remaining);
        uint256 walletLeft = remainingForWallet(msg.sender);
        if (tokenAmount > walletLeft) revert ExceedsMaxPerWallet(tokenAmount, walletLeft);

        uint256 cost = quote(tokenAmount);
        if (cost > maxCost) revert CostAboveMax(cost, maxCost);

        // Effects
        totalSold += tokenAmount;
        purchased[msg.sender] += tokenAmount;

        // Interactions: payment goes straight to the recipient, the contract never holds buyer funds.
        address recipient = paymentRecipient;
        uint256 recipientBefore = paymentToken.balanceOf(recipient);
        paymentToken.safeTransferFrom(msg.sender, recipient, cost);
        if (recipient != msg.sender && paymentToken.balanceOf(recipient) - recipientBefore != cost) {
            revert TransferAmountMismatch();
        }

        uint256 buyerBefore = saleToken.balanceOf(msg.sender);
        saleToken.safeTransfer(msg.sender, tokenAmount);
        if (saleToken.balanceOf(msg.sender) - buyerBefore != tokenAmount) revert TransferAmountMismatch();

        emit Purchased(msg.sender, tokenAmount, cost);
    }

    // ---------------------------------------------------------------------------------------------------------------
    // Admin
    // ---------------------------------------------------------------------------------------------------------------

    /**
     * @notice Sets the price, in payment token base units per 1 whole sale token.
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

    /// @notice Sets the maximum sale tokens per `buy` call (0 = no limit).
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

    /// @notice Sets where payment tokens are sent.
    function setPaymentRecipient(address newRecipient) external onlyOwner {
        if (newRecipient == address(0)) revert ZeroAddress();
        paymentRecipient = newRecipient;
        emit PaymentRecipientUpdated(newRecipient);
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
    /// @dev The contract never holds buyer funds (payments are forwarded during `buy`), so nothing here can move them.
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

    function _inWindow() private view returns (bool) {
        if (startTime != 0 && block.timestamp < startTime) return false;
        if (endTime != 0 && block.timestamp >= endTime) return false;
        return true;
    }
}
