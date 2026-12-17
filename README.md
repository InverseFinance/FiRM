     /$$$$$$$$ /$$ /$$$$$$$  /$$      /$$
    | $$_____/|__/| $$__  $$| $$$    /$$$
    | $$       /$$| $$  \ $$| $$$$  /$$$$
    | $$$$$   | $$| $$$$$$$/| $$ $$/$$ $$
    | $$__/   | $$| $$__  $$| $$  $$$| $$
    | $$      | $$| $$  \ $$| $$\  $ | $$
    | $$      | $$| $$  | $$| $$ \/  | $$
    |__/      |__/|__/  |__/|__/     |__/
# Fixed Rates Market
FiRM is an over collateralized money market protocol for borrowing DOLA at a fixed price, over an arbitrary period of time. This is accomplished with the *Dola Borrowing Rights* (**DBR**) token.
One DBR token gives the right to borrow one DOLA for one year. As time progresses, DBR will be burnt from the borrower's wallet at a rate that depends on their debt. A borrower may repay their loan at any time, and sell their DBR at a potential profit, if interest rates have gone up.

## Architecture
Simplified overview of the FiRM architecture:
<img src="SimplifiedArchitecture.png" height="600" >
### Market
The market contract is the central contract of the FiRM protocol and contains most logic pertaining to borrowing and liquidations. A DOLA Fed mints DOLA to a market, which is then available to borrow for users holding DBR, using the Borrow function.

A borrow controller contract is connected to the market, which may add additional logic to who and how much is allowed to be borrowed.

If a borrower's credit limit falls below the value of their outstanding debt, a percentage of their collateral may be liquidated on behalf of the protocol. The liquidation carries an additional fee, which will be paid out to the liquidator, and may benefit protocol governance as well.

### DBR
The DBR contract is a non-standard ERC-20 contract. As a user borrows DOLA, DBR are slowly burned from the user’s wallet to pay for the borrowing. Since the burn rate is deterministic depending on the user's debt, it's only necessary to update the accrued debt whenever the borrower increase or decrease their debt position.

If a user's DBR balance falls below 0, the burn will continue as the user accrues a deficit. The user can be forced to replenish their DBR balance through a *forced replenishment*. Force replenishments will mint fresh DBR tokens to a user, a sufficiently high price, that it's unnecessary to  query an oracle about the market value of DBR tokens. To pay for the forced replenishment, additional DOLA debt is accrued to the borrower. Forced replenishments can be initiated by anyone and will immediately pay out  a percentage of the debt accrued by the action to the caller.

### Escrows
Each wallet has a unique escrow contract, one for every deployed market. Their primary purpose is holding a user’s collateral, but may have additional functionality that allow borrowers to use their collateral for voting, yield farming etc.

See [StakingRewards escrow integration](docs/StakingRewardsEscrow.md) for staking collateral in a Synthetix-style rewards pool.

### Fed
Feds are a class of contracts in the Inverse Finance ecosystem responsible for minting DOLA in a way that preserves the peg and can't be easily abused. In the FiRM protocol, the role of the Fed is to supply and remove DOLA to and from markets.

# Set-up
FiRM is built using [Foundry](https://book.getfoundry.sh/getting-started/installation).

## Test
To run tests, you must first add an `RPC_MAINNET` rpc endpoint to your local `.env` file.

To generate a coverage summary run `forge coverage`, and `forge coverage --reprot lcov` for a full coverage report. To generate a human readable document from the lcov.info file, use the following command:
`genhtml -o report --branch-coverage`

## Deploy replacement borrowing helpers

The deployed ALE exposes its release string through `version()`. Deploy the no-argument `AeroDbrSwapExecutor` once for ALE and the DBR Rewards Helper. If it is already deployed, reuse that address. The script verifies its runtime bytecode and configures ALE to use it. Only the standalone Curve helpers copy their DBR pool settings from the source.

Read `dbrSwap()` to identify the active route. Quote off-chain before signing and include the DBR purchase cost in the debt when checking coverage at the minimum fill. The new ALE's `approximateDolaAndDbrNeeded` reverts with `UseExternalQuote`. Governance can switch routes with `setDbrSwap` after verifying the executor and frontend support. The Rewards Helper is configured independently by governance with `setCurvePool(executor, 0, 1, 2)`. Only the Rewards Helper can call `exchange`. Public DBR purchases and sales pull tokens from the caller.

The ALE deployment script copies settings from existing mainnet helpers. Prepare a reviewed list of supported markets from the source ALE, including markets that still need a deleveraging path. Review the enabled exchange proxies used by those markets and any standalone Curve helpers that need replacement.

Set these inputs in the deployment environment.

| Input | Value |
| --- | --- |
| `PRIVATE_KEY` | Deployment signer, which holds temporary governance |
| `ALE_SOURCE` | Existing ALE address to copy |
| `ALE_DBR_EXECUTOR` | Address of the shared Ethereum Aero CL50 executor from the same build |
| `ALE_MARKETS` | Comma-separated list of source markets |
| `ALE_EXCHANGE_PROXIES` | Comma-separated list of enabled source proxies, required when any listed market uses a proxy |
| `CURVE_HELPER_SOURCES` | Optional comma-separated list of standalone Curve helpers to replace |
| `ALE_GOV` | Final governance address, defaulting to Inverse Finance governance |
| `ALE_DBR_POOL` | Optional constructor bootstrap pool for standalone Curve helpers only |

Simulate with `forge script scripts/ALEDeploy.s.sol:ALEDeploy --rpc-url mainnet`. For an approved deployment, append `--slow --broadcast` so each transaction succeeds before Forge sends the next one. Keep the Forge receipts and the printed addresses for governance.

If a broadcast stops partway through, call the same script with `--sig 'resume(address,address[])'` followed by the replacement ALE address and the replacement Curve addresses in source order. Pass the zero address for each deployment that did not land. Use the same build and configuration inputs, then simulate before broadcasting the remaining work.

Before governance claims each replacement, run the script with `--sig 'verify(address,address[])'` and the replacement addresses against mainnet. Compare the live settings to the reviewed source configuration. Governance calls `claimPendingGov()` on each replacement and calls `setALE(newALE)` on any reused Pendle converter that is bound to the old ALE.

For every active BorrowController, its operator grants borrowing access to the replacements and revokes each affected legacy entry in the same batch where possible. If batching is unavailable, revoke legacy borrowing first. Update integrations to the new helper addresses after verification. Users need fresh helper-bound signatures and token approvals as applicable.

