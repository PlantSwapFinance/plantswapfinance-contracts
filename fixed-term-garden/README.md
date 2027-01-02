# PlantSwap fixed term gardens

`src/FixedTermGarden.sol` lets users lock PLANT for a fixed term and earn PLANT from the MasterGardener. One contract
is deployed per term, and each one is its own MasterGardener pool:

| Garden | Term | Receipt symbol |
| --- | --- | --- |
| 6 months | 182 days | `fPLANT-6M` |
| 1 year | 365 days | `fPLANT-1Y` |
| 3 years | 1095 days | `fPLANT-3Y` |

Only the term is fixed, not the rate: a garden's APR depends on its allocation points and on how much is staked in it.
The frontend is the Gardens page of `plantswap-app`.

Foundry project, separate from the legacy 0.6 contracts at the root of this repository.

```sh
cd fixed-term-garden
git submodule update --init --recursive
forge test
BSC_RPC_URL=https://bsc-dataseed.bnbchain.org forge test --match-contract Fork   # against the real MasterGardener
```

## How it works

- The MasterGardener accepts each token in one pool only, and PLANT already has its pool. So each garden is itself an
  ERC20 "receipt" token, and **the garden's address is the token added to the MasterGardener**. The garden mints one
  receipt per PLANT staked and stakes it in its pool. Receipts cannot reach a user, so the garden is the only staker of
  its pool and gets all of its rewards, which it shares in proportion to the PLANT staked.
- `deposit(amount)` opens a position with its own unlock time. A second deposit does not extend the first one.
- `claim()` pays the rewards at any time, without unlocking anything. `deposit` and `withdraw` also pay them.
- `withdraw(positionId)` returns the PLANT once the term is over. There is no early exit, not even for a fee.
- After its term a position keeps earning until it is withdrawn.
- `emergencyWithdraw(positionId)` does the same without calling the MasterGardener, in case it ever fails. The term
  still applies. Rewards not collected from the pool yet go to the other stakers.
- PLANT sent directly to a garden is shared between its stakers, so a garden can be topped up with a bonus.

### Owner powers

| Function | Effect |
| --- | --- |
| `setDepositsPaused(bool)` | stops or reopens new deposits; claims and withdrawals always work |
| `release()` | lifts every lock at once and closes deposits for good, to wind a garden down; cannot be undone |
| `rescueTokens(token, to, amount)` | sends out another token received by mistake, never PLANT |

The owner cannot take staked PLANT or rewards, extend a lock, or change the term. Separately, the owner of the
MasterGardener decides the allocation points: setting them to 0 stops the rewards of a garden while its stakers are
still locked. Use `release()` in that case.

Ownership moves in two steps (`transferOwnership`, then `acceptOwnership`). `renounceOwnership` is disabled.

## Launch

1. **Deploy** the three gardens. The deployer only pays gas: the script sets the main PlantSwap.finance wallet
   (`0x54195fd92Ce010B4273A5948A1061b40Dd944De4`) as owner. Simulate first, then deploy:

   ```sh
   export BSC_RPC_URL=https://bsc-dataseed.bnbchain.org BSCSCAN_API_KEY=...
   forge script script/DeployFixedTermGardens.s.sol --rpc-url bsc                                      # simulate
   forge script script/DeployFixedTermGardens.s.sol --rpc-url bsc --account <keystore> --broadcast --verify
   ```

2. **Add each garden to the MasterGardener**, from its owner wallet: `add(allocPoint, <garden address>, 0, true)`. The
   deposit fee must be 0: with a fee, deposits revert.
3. **Activate each garden**: `activate(pid)`, with the id of its pool (`poolLength() - 1` right after `add`). Anyone can
   call it, and the garden checks the pool.
4. **Show them in the app**: set the three addresses in `plantswap-app` `src/config/constants/fixedTermGardens.ts`.

### Allocation points

The yearly rewards of a garden are `plantPerBlock * blocks per year * allocPoint / totalAllocPoint`. Adding points to a
garden takes the same share from every other pool, unless another pool is lowered with `set`. Longer terms need a higher
APR to be worth the lock, so raise the points of a garden when its stake grows faster than that of a shorter term.

## Addresses

Not deployed yet.
