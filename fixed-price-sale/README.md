# PlantSwap foundation fixed price sale

`src/PlantswapFixedPriceSale.sol` sells the tokens the foundation collects from its share of pool rewards (PLANT) at
a fixed USD price, paid in stablecoins (BUSD, USDT, USDC), instead of selling them into the liquidity pools. Buyers get
zero slippage and usually a discount, and the pools see no sell pressure. Proceeds are split 45% foundation, 45% buy
back and burn, 10% dev fund. The frontend is the `/foundation/buy` page of `plantswap-app`.

Foundry project, separate from the legacy 0.6 contracts at the root of this repository.

```sh
cd fixed-price-sale
git submodule update --init --recursive   # forge-std, OpenZeppelin v5.7.0
forge test
```

## How it works

- **Price**: `price` is in USD with 18 decimals per 1 whole PLANT (0.02 USD = `20000000000000000`). Every accepted
  stablecoin counts as exactly 1 USD. There is no oracle, by design.
- **Stablecoins**: buyers pay with any accepted stablecoin (BUSD, USDT and USDC on BSC; all three have 18
  decimals there). `paymentTokens()` lists them with their on/off status. `buy(amount)` and `quote(amount)` use
  the default one (`paymentToken()`, the first listed at deploy). `buyWith(token, amount, maxCost)` and
  `quoteIn(token, amount)` take any accepted one. Payment tokens with 0 to 18 decimals are supported.
- **Payment split**: each payment is split between the payees in the same transaction (`payees()`):

  | Payee | Share | Purpose |
  | --- | --- | --- |
  | Foundation | 45% | foundation treasury (also gets the rounding remainder, at most a few wei) |
  | Buy back and burn wallet | 45% | buys PLANT at market price and burns it |
  | Dev fund | 10% | development fund |

  The contract never keeps stablecoins: the payment is pulled from the buyer and paid out in the same transaction.
- `quote` rounds up, so the foundation is never short-changed.
- `saleOpen()` is false when paused, outside the sale window, sold out, or when the default stablecoin is disabled.
- The sale token must have 18 decimals and is immutable. Fee-on-transfer tokens are rejected (balance checks revert).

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
3. **Set the price**: `setPrice(newPrice)` in USD with 18 decimals per PLANT (0.0087 USD = `8700000000000000`). Check it with `quote(1e18)`.
4. **Take tokens back**: `withdrawUnsold(to, amount)`.
5. **Change where payments go**: `setPayees([(foundation, 4500), (buyback, 4500), (devFund, 1000)])`, shares in bps
   summing to 10 000, at most 5 payees. Only affects future purchases.
6. **Stablecoins**: `addPaymentToken(token)` (only 1 USD stablecoins without transfer fees, at most 10 ever),
   `setPaymentTokenEnabled(token, false)` to stop one (e.g. it depegs: until then buyers can pay with the cheaper
   coin), `setDefaultPaymentToken(token)` for the one used by `buy` / `quote`.
7. **Tokens sent here by mistake**: `rescueTokens(token, to, amount)` (not for PLANT, use `withdrawUnsold`).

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

### 1. Testnet rehearsal (BSC testnet, 97)

PLANT and the stablecoins have no testnet deployment, so `script/testnet/DeployTestnetSale.s.sol` deploys faucet
tokens (tPLANT, tBUSD, tUSDT, tUSDC; anyone can call `mint(to, amount)` for up to 10 000 per call), deploys the
sale with the deployer as owner (price increase cooldown 10 minutes, to rehearse), funds it with 1 000 000 tPLANT
and opens it.

```sh
export BSC_TESTNET_RPC_URL=https://data-seed-prebsc-1-s1.bnbchain.org:8545 BSCSCAN_API_KEY=...
forge script script/testnet/DeployTestnetSale.s.sol --rpc-url bsc_testnet --account <keystore> --broadcast --verify
```

Then:
1. Set the sale address for chain 97 in `plantswap-app` `src/config/constants/contracts.ts` (`plantswapFixedPriceSale`).
2. Mint test stablecoins to a test wallet from BscScan (`mint` on tBUSD / tUSDT / tUSDC).
3. On `/foundation/buy` (testnet): check price, remaining, cost and discount display, approve + buy, the 45/45/10 split
   on BscScan, the per-purchase / per-wallet errors, pause and unpause, a price change, sold out (`withdrawUnsold`).
4. Rehearse the multisig flow: `transferOwnership(multisig)` then `acceptOwnership()` from the multisig.

The market price is undefined on testnet (no PLANT pair there), so the discount line shows `-`.

### 2. Mainnet (BSC, 56)

The deployer only pays gas: it sets the multisig as owner directly. Simulate first (no `--broadcast`), then deploy:

```sh
export BSC_RPC_URL=https://bsc-dataseed.bnbchain.org BSCSCAN_API_KEY=...
export SALE_TOKEN=0x58BA5Bd8872ec18BD360a9592149daed2fC57c69 \
  PAYMENT_TOKENS=0xe9e7CEA3DedcA5984780Bafc599bD69ADd087D56,0x55d398326f99059fF775485246999027B3197955,0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d \
  OWNER=<foundation multisig> FOUNDATION=<foundation treasury> BUYBACK=<buy back and burn wallet> DEV_FUND=<dev fund> \
  PRICE=<USD 1e18 per PLANT> MIN_PRICE=<floor>
forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc                                      # simulate
forge script script/DeployFixedPriceSale.s.sol --rpc-url bsc --account <keystore> --broadcast --verify
```

Payment tokens above: BUSD, USDT (BSC-USD), USDC (Binance-Peg); the first is the default. Candidate payees from the
contracts README: buy back and burn `0xE5EA440fF25472B09BA31371BF154ed05f1d0182`, dev fund
`0xcab64A8d400FD7d9F563292E6135285FD9E54980`; confirm them and the foundation treasury before deploying.

After deploy: the multisig sends PLANT to the sale and calls `unpause()`; set the address for chain 56 in
`plantswap-app`. The ABI is exported to `../abi/plantswapFixedPriceSale.json`.

## Addresses

| Network | Address |
| --- | --- |
| BSC (56) | not deployed yet |
| BSC testnet (97) | not deployed yet |
