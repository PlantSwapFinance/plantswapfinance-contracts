# PlantSwap foundation fixed price sale

`src/PlantswapFixedPriceSale.sol` sells the tokens the foundation collects from its share of pool rewards (PLANT) at
a fixed price in a stablecoin (BUSD), instead of selling them into the liquidity pools. Buyers get zero slippage and
usually a discount, and the pools see no sell pressure. The frontend is the `/foundation/buy` page of `plantswap-app`.

Foundry project, separate from the legacy 0.6 contracts at the root of this repository.

```sh
cd fixed-price-sale
git submodule update --init --recursive   # forge-std, OpenZeppelin v5.7.0
forge test
```

## How it works

- `buy(amount)` takes `quote(amount)` stablecoin from the buyer (they approve it first) and sends `amount` sale tokens.
  The stablecoin goes straight to `paymentRecipient` (the treasury), so the contract never holds buyer funds.
- `quote(amount) = ceil(amount * price / 1e18)`: rounded up, the foundation is never short-changed.
- `price` is in payment token base units per 1 whole sale token. BUSD has 18 decimals, so 0.02 BUSD = `20000000000000000`.
  For a 6-decimal stablecoin, 0.02 = `20000`. Always read the payment token decimals, never assume 18.
- `buyWithMaxCost(amount, maxCost)` is the same as `buy` with an explicit cost limit.
- `saleOpen()` is false when paused, outside the sale window, or sold out.
- The sale token must have 18 decimals. Fee-on-transfer tokens are rejected (balance checks revert).
- One payment token per contract; the token addresses are immutable. For a second stablecoin, deploy a second sale.
- No oracle: the price is whatever the owner sets.

### Limits (all `0` = off)

| Setting | Meaning |
| --- | --- |
| `maxPerPurchase` | max sale tokens per `buy` call |
| `maxPerWallet` | max sale tokens one address can buy over the whole sale (`purchased(addr)`, `remainingForWallet(addr)`); slows bots and whales, one person can still use many addresses |
| `saleCap` | lifetime max sold (`totalSold`), in addition to the balance held |
| `startTime` / `endTime` | sale window, `endTime` exclusive |
| `minPrice` | floor under `price`, protects against a typo |

### Price changes

- Lower the price: immediate.
- Raise the price: at most `maxPriceIncreaseBps` per call (deploy default +20%), and at most once per
  `priceIncreaseCooldown` (deploy default 1 day). Both are fixed at deploy. A buyer who approved exactly the quoted
  amount can never be charged more: the transfer fails instead.
- Need to stop the sale at once (market moved, bug)? `pause()`. Then step the price, then `unpause()`.

## Running the sale (foundation playbook)

The owner is the foundation multisig. Every call below is a multisig transaction on the sale contract.

1. **Top up**: transfer PLANT to the sale contract address. That is all: `tokensRemaining()` is its balance
   (limited by `saleCap` if set). No approval or function call needed.
2. **Open / close**: the contract is deployed paused. `unpause()` opens it, `pause()` closes it.
3. **Set the price**: `setPrice(newPrice)` in BUSD wei per PLANT. Check the result with `quote(1e18)`.
4. **Take tokens back**: `withdrawUnsold(to, amount)`.
5. **Change the treasury**: `setPaymentRecipient(addr)`.
6. **Tokens sent here by mistake**: `rescueTokens(token, to, amount)` (not for PLANT, use `withdrawUnsold`).

`renounceOwnership` is disabled. Ownership moves in two steps: `transferOwnership(new)` then `acceptOwnership()` from the new owner.

### Discount policy (suggested)

- Set the price a few percent below the market price shown on the PlantSwap BUSD pair (suggested: 5%), rounded to a
  readable number. The page shows buyers the market price and their discount.
- Review it weekly, or when the market moves more than 10%. If the market falls below the fixed price, nobody buys,
  which costs nothing: lower the price or wait.
- If the market rises far above the fixed price, bots will buy everything at the discount: pause, raise in steps,
  then reopen. Use `maxPerPurchase` / `maxPerWallet` to spread the sale over more buyers.
- Set `minPrice` to the lowest price the foundation will ever accept.

## Deploy

The deployer only pays gas: it sets the multisig as owner directly.

```sh
export BSC_TESTNET_RPC_URL=https://data-seed-prebsc-1-s1.bnbchain.org:8545 BSCSCAN_API_KEY=...
SALE_TOKEN=0x... PAYMENT_TOKEN=0x... OWNER=0x... PAYMENT_RECIPIENT=0x... PRICE=20000000000000000 \
  forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc_testnet --account deployer --broadcast --verify
```

Use `--rpc-url bsc` for mainnet. Then set the address in `plantswap-app` `src/config/constants/contracts.ts`
(`plantswapFixedPriceSale`, chain 56 or 97). The ABI is exported to `../abi/plantswapFixedPriceSale.json`.

## Mainnet addresses

| Network | Address |
| --- | --- |
| BSC (56) | not deployed yet |
| BSC testnet (97) | not deployed yet |
