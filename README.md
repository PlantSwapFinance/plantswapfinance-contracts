# 🌱 PlantSwap Token and Farming Smart Contract

The Solidity contracts of [PlantSwap](https://plantswap.finance), a DeFi app on BNB Smart Chain: the PLANT token (BEP-20), the farms and gardens that pay PLANT to stakers, the vertical gardens, the NFTs and the fixed price sale.

- [Contract addresses and what each one does](https://plantswap.finance/documentation/contracts)
- [Developer reference](https://plantswap.finance/documentation/developers): read farms and stakes from code, pool IDs, prefilled swap links
- [PLANT token facts](https://plantswap.finance/plant-token)
- [Risks and owner powers](https://plantswap.finance/documentation/defi-risks)
- [Source of the web app](https://github.com/PlantSwapFinance/plantswap-app)

## Deployed Contracts / Hash

### BSCMAINNET

- Plant Token 0x58BA5Bd8872ec18BD360a9592149daed2fC57c69
    https://bscscan.com/token/0x58BA5Bd8872ec18BD360a9592149daed2fC57c69
- MasterGardener 0x350c56f201f5BcB23F019748123a02e53F8039C4
    https://bscscan.com/address/0x350c56f201f5bcb23f019748123a02e53f8039c4


- Plantswap Gardeners (NFT) 0xA7C25c199BC8Dd06c4Edd2Ea8aEbCeC40A404c03
    https://bscscan.com/address/0xA7C25c199BC8Dd06c4Edd2Ea8aEbCeC40A404c03
- Plantswap Gardeners Profile 0x17cc3aD4eB998F9D876352486217853a8847d920
    https://bscscan.com/address/0x17cc3aD4eB998F9D876352486217853a8847d920
- Plantswap Gardeneing School 0x74CCd4C82ac10AB1413cDF1A87393eFA94CEcaB9
    https://bscscan.com/address/0x74CCd4C82ac10AB1413cDF1A87393eFA94CEcaB9
- Plantswap Gardeneing Board 0x3Aa24E75F5DF7c436A989DE4f87e3B45827a1b2A
    https://bscscan.com/address/0x3Aa24E75F5DF7c436A989DE4f87e3B45827a1b2A

### PlantSwap Binance Smart Chain Address

- 🌱 Main - PlantSwap.finance
        https://bscscan.com/address/0x54195fd92Ce010B4273A5948A1061b40Dd944De4
- 🌲 The PlantSwap Development Fund
        https://bscscan.com/address/0xcab64A8d400FD7d9F563292E6135285FD9E54980
- 🔥 Address use to burn token
        https://bscscan.com/address/0x58915bDC4E89db019849C7f43841f0AeCd1DcfC0
- 🌲 Address use for contribution to nonprofits
        https://bscscan.com/address/0x3c9EB506C8Eaa64bA5f274B5188ae64Ce0c364A5
- Address use for buy back and burn (Vertical Garden, Fixed Price Sale)
        https://bscscan.com/address/0xE5EA440fF25472B09BA31371BF154ed05f1d0182
- 💸 Address use for operating expanse
        https://bscscan.com/address/0x48Ed3104659C4ae85Ca655Bb37B1E6737ADc67B3
- 💻 Address use for test and dev
        https://bscscan.com/address/0xb57f4678fc7b6dC1b0ef174994f7E47E2Ee04B4C

### Fixed Price Sale

Sells the PLANT the foundation collects at a fixed USD price, paid in stablecoins. Proceeds: 45% foundation,
45% buy back and burn, 10% operating expenses. Source, tests and playbook in [fixed-price-sale/](fixed-price-sale/README.md).

- PlantswapFixedPriceSale 0xF766fC6EA3d2811abbcCd8dc1a31f808a278D5fb
    https://bscscan.com/address/0xF766fC6EA3d2811abbcCd8dc1a31f808a278D5fb

### Fixed Term Gardens

Lock PLANT for 6 months, 1 year or 3 years and earn PLANT. One contract per term, each one its own MasterGardener pool.
Source, tests and launch steps in [fixed-term-garden/](fixed-term-garden/README.md).

- Not deployed yet

### VerticalGarden (Beta)
- Vertical Garden Beta 1.0 Stake:Cake Earn:Cake+Plant 0xBCb7b63B90459D536200Eb73f5b4D746da52A411 (public beta)
- Vertical Garden Beta 1.0 Stake:Cake Earn:Oddz+Plant 0x32121B2a1eD671dd0F1FC28Fffb5F1500b08A327 (public beta)
- Vertical Garden Beta 1.0 Stake:Brew Earn:Brew  0xE7F2a4EAaFf2532DA98dC8d987D7C19B6803Fcac (public beta)
- Vertical Garden Beta 1.0 Stake:EGGP Earn:EGGP+Plant  0x57BA57DCDd0f8D7620762209B1B118321A7F8Aa0 (public beta)
- Vertical Garden Beta 1.0 Stake:Cake Earn:CHESS+Plant  0x81AD11FfF34D49D433596c4b9670fc65F62f65D7 (public beta)

## Still in dev-test

- Vertical Garden Beta 1.0 Stake:Banana Earn:Banana 0x99a942EeD12fa1ae1cAe1683699D76acc533cd6a  (in-test)

- Vertical Garden Beta 1.0 Stake:Cake/BNB PCS LP's Earn:Cake 0xa7072CE9966f5F6f8589b45E08aE924569Dd8Fa0 (in-test)
