# SealOnImd (SEAL)

[SealOnImd](src/SealOnImd.sol) is a fixed-supply ERC-20. The constructor mints
1,000,000,000 SEAL to its immediate caller (`msg.sender`) in one transaction
and emits one `Transfer` from the zero address. Every transfer credits the
recipient with the full amount. There are no token fees, rebases, or transfer
restrictions beyond standard ERC-20 balance, allowance, and address checks.

## Deployment

| Parameter | Value |
| --- | --- |
| Network | Ethereum mainnet (chain ID 1) |
| Contract | `src/SealOnImd.sol:SealOnImd` |
| Constructor arguments | `[]` |
| Name / symbol | `SealOnImd` / `SEAL` |
| Decimals | 18 |
| Total supply in base units | `1000000000000000000000000000` |

The IMD launch uses `ProjectFactory.launchCustom`. The factory receives all
SEAL at creation. A direct deployment would give the entire supply to the
direct deployer. There are no linked libraries, companion contracts, external
constructor calls, or initialization steps.

The launch operator prepares the manifest and verifies the following allocations.
The factory executes them in order after creation.

| Destination | Share | SEAL |
| --- | ---: | ---: |
| Swarm MerkleDistributor | 10% | 100,000,000 |
| SEAL/IMD pool allocation | 80% | 800,000,000 |
| Requester at `0xfa04f15c8c5b9c8d6b80c968dc0523365c623db3` | 10% | 100,000,000 |

The pool pairs SEAL with IMD at `0xd34a99bc0f67ae1bbd63c660e6d0b0dd03e263b7`.
The launch uses a 1.25% pool fee (`12500`), tick spacing `60`, and an opening
market cap of 12,086 IMD (`12086000000000000000000` base units). The deployer
derives the opening price. The token has no knowledge of the pool or allocations.

## After launch

The launch operator verifies the deployed code, mint event, supply, and
distribution. No token settings or maintenance calls are required. There is
no owner, upgrade mechanism, additional mint or burn function, pause, or
recovery power. Holders are responsible for checking recipients and managing
allowances. An approval of the maximum `uint256` remains unlimited until
changed. Use `approve(spender, 0)` to revoke it.

## Local checks

Foundry and Solidity 0.8.26 are required. [foundry.toml](foundry.toml) pins the
compiler, Cancun EVM, 200 optimizer runs, and `bytecode_hash = "none"`.
The five Solidity sources needed from `@openzeppelin/contracts` 5.4.0 are
vendored unchanged under [lib/openzeppelin-contracts](lib/openzeppelin-contracts)
with their [MIT license](lib/openzeppelin-contracts/LICENSE). With the compiler
installed, the project builds offline without package installation or an RPC.

```sh
forge build
FOUNDRY_FUZZ_SEED=0x9bfbe540ac45b4301bbfe80b5d6d4ff79fb9e87ca20d841c465c71b721895714 forge test
forge fmt --check
```

[The tests](test/SealOnImd.t.sol) check metadata, CREATE2 issuance, transfer
events, launch balances, approvals, failed transfers, and supply conservation.
They simulate the SEAL transfers for distribution and trading. The launch
verifier separately exercises pool initialization and swaps with Uniswap v4.
Independent review remains a pre-launch responsibility.
