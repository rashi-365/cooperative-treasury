# Cooperative Treasury

A Solidity-based shared treasury for a cooperative of artisans.

The contract replaces an opaque aggregator payout process with an on-chain, transparent distribution system:

> Buyer payment → Treasury → Current member shares → Individual withdrawable balances

Members can inspect their current share and accumulated balance on-chain. Cooperative administrators can add, remove, and rebalance members while keeping total active shares fixed at 10,000 basis points.

## Problem

A local aggregator collects buyer payments from multiple artisans and distributes the money later, often with unclear deductions and no transparent calculation.

This project implements the same basic aggregation function using a transparent smart contract:

* Buyer funds enter a shared treasury.
* Current cooperative members have visible shares.
* Shares are stored on-chain and can be updated.
* Removed members receive no share from future payments.
* Members withdraw their own accumulated balance.
* Payments are never pushed to every member in a single transaction.
* Integer-division leftovers are explicitly tracked and carried forward.
* Cooperative administration is access-controlled.

## Technology

* Solidity `0.8.24`
* Foundry
* OpenZeppelin Contracts
* Base Sepolia
* Ethereum-compatible smart contract architecture
* Pull-payment pattern

## Repository Structure

```text
cooperative-treasury/
├── src/
│   └── CooperativeTreasury.sol
├── test/
│   └── CooperativeTreasury.t.sol
├── script/
│   └── Deploy.s.sol
├── foundry.toml
├── remappings.txt
├── .gitignore
├── .env.example
└── README.md
```

## How Shares Work

The contract uses a fixed denominator of:

```text
10,000
```

Therefore:

```text
10,000 = 100%
1,000  = 10%
500    = 5%
```

For example:

```text
Alice   = 6,000 = 60%
Bob     = 4,000 = 40%
Total   = 10,000
```

If the treasury receives 10 ETH:

```text
Alice receives credit for 6 ETH
Bob receives credit for 4 ETH
```

The ETH is not immediately transferred to Alice or Bob.

Instead:

```text
pendingWithdrawals[Alice] = 6 ETH
pendingWithdrawals[Bob]   = 4 ETH
```

Each member later calls:

```solidity
withdraw()
```

to receive their own balance.

## Why Pull Payments?

The contract deliberately does not send ETH to every member inside the payment transaction.

A push-based implementation would look conceptually like:

```text
for every member:
    send ETH to member
```

That creates unnecessary gas usage and can introduce failure or reentrancy concerns if a recipient behaves unexpectedly.

This implementation instead credits balances:

```text
buyer
  |
  v
treasury
  |
  +---- Alice balance
  |
  +---- Bob balance
  |
  +---- Charlie balance
```

Members withdraw independently.

## Adding Members

The first member is added with 100% of the shares:

```solidity
treasury.addInitialMember(alice);
```

This gives:

```text
Alice = 10,000
```

Additional members are added by transferring part of an existing member's share.

For example:

```solidity
treasury.addMember(
    bob,
    4000,
    alice
);
```

The result is:

```text
Alice = 6,000
Bob   = 4,000
Total = 10,000
```

This means the share denominator remains fixed during the membership change.

## Removing Members

A member is removed by redistributing their existing share to another active member.

Example:

```solidity
treasury.removeMember(
    charlie,
    bob
);
```

If Charlie had:

```text
Charlie = 2,000
```

then Charlie becomes inactive and Bob receives those 2,000 shares.

The total remains:

```text
10,000
```

A removed member cannot receive any portion of future deposits.

Their previously accrued balance is not deleted. If they earned money before leaving, they retain the right to withdraw that already-earned balance.

## Updating Shares

Multiple members can have their shares changed atomically:

```solidity
treasury.updateShares(
    members,
    newShares
);
```

The new shares must add up to exactly:

```text
10,000
```

For example:

```text
Before:

Alice = 6,000
Bob   = 4,000

After:

Alice = 7,000
Bob   = 3,000
```

The contract rejects an update such as:

```text
Alice = 6,000
Bob   = 3,000
Total = 9,000
```

because the active share total must remain exactly 10,000.

## Payment Splitting

Suppose the current members are:

```text
Alice = 5,000 = 50%
Bob   = 3,000 = 30%
Charlie = 2,000 = 20%
```

A buyer sends:

```text
10 ETH
```

The treasury calculates:

```text
Alice   = 10 ETH × 5,000 / 10,000
        = 5 ETH

Bob     = 10 ETH × 3,000 / 10,000
        = 3 ETH

Charlie = 10 ETH × 2,000 / 10,000
        = 2 ETH
```

The balances become:

```text
Alice   = 5 ETH
Bob     = 3 ETH
Charlie = 2 ETH
```

## Joining Mid-Cycle

Suppose a payment has already been received while Alice and Bob are members:

```text
Alice = 60%
Bob   = 40%
```

A later member, Charlie, joins.

The cooperative can transfer 20% of Alice's share to Charlie:

```text
Alice   = 40%
Bob     = 40%
Charlie = 20%
```

The earlier payment is not recalculated.

Charlie only participates in payments that occur after Charlie becomes an active member.

This prevents historical payouts from being retroactively changed.

## Leaving Mid-Cycle

If Charlie later leaves:

```text
Alice   = 40%
Bob     = 40%
Charlie = 20%
```

and Charlie's 20% is transferred to Bob:

```text
Alice = 40%
Bob   = 60%
Charlie = inactive
```

Future payments are therefore:

```text
Alice = 40%
Bob   = 60%
Charlie = 0%
```

Charlie retains only any balance accumulated before removal.

## Rounding

Solidity performs integer division.

For example, if:

```text
Payment = 1 wei
Alice   = 50%
Bob     = 50%
```

the calculation may produce:

```text
Alice = 0 wei
Bob   = 0 wei
```

The remaining:

```text
1 wei
```

must not disappear.

The contract stores it in:

```solidity
carriedRemainder
```

The next payment adds the remainder:

```text
new distributable amount =
new payment + carried remainder
```

Therefore, rounding dust is explicitly accounted for and eventually participates in a later distribution.

## Access Control

Only an account with:

```solidity
COOPERATIVE_ADMIN_ROLE
```

can:

* Add members
* Remove members
* Update shares

Ordinary buyers and members cannot modify the cooperative's membership table.

The contract uses OpenZeppelin `AccessControl`.

## Withdrawal Security

The withdrawal function uses the checks-effects-interactions pattern.

Before sending ETH:

```solidity
pendingWithdrawals[msg.sender] = 0;
```

Only then does the contract perform the external ETH transfer.

The function is also protected by OpenZeppelin's `ReentrancyGuard`.

This prevents a member from calling `withdraw()` repeatedly against the same balance.

## Running the Project

### Requirements

Install Foundry:

```bash
curl -L https://foundry.paradigm.xyz | bash
```

Then:

```bash
foundryup
```

Verify:

```bash
forge --version
```

### Install Dependencies

From the project directory:

```bash
forge install foundry-rs/forge-std --no-commit
```

Install OpenZeppelin:

```bash
forge install OpenZeppelin/openzeppelin-contracts --no-commit
```

### Build

```bash
forge build
```

### Run Tests

```bash
forge test
```

For verbose output:

```bash
forge test -vv
```

For maximum trace information:

```bash
forge test -vvvv
```

## Expected Test Coverage

The test suite covers the challenge's eight judging areas:

1. Shares are read from an on-chain updatable member table.
2. Removed members do not receive future payments.
3. Member management is admin-gated.
4. Payments use pull withdrawals rather than pushing ETH to members.
5. Rounding remainder is explicitly accounted for.
6. Active shares always equal the fixed 10,000 denominator.
7. The same withdrawal cannot be executed twice.
8. Credentials are kept outside tracked repository files.

The tests also cover a member joining and leaving during the treasury lifecycle.

## Deployment

Create a local `.env` file:

```env
PRIVATE_KEY=your_private_key
BASE_SEPOLIA_RPC_URL=your_base_sepolia_rpc_url
```

Never commit `.env`.

Load the variables into your shell or use your preferred environment-variable workflow.

Build first:

```bash
forge build
```

Then deploy to Base Sepolia:

```bash
forge script script/Deploy.s.sol:DeployCooperativeTreasury \
    --rpc-url $BASE_SEPOLIA_RPC_URL \
    --broadcast
```

The deployer becomes:

```text
DEFAULT_ADMIN_ROLE
COOPERATIVE_ADMIN_ROLE
```

After deployment, the admin can configure cooperative members.

## Security Considerations

This project is an educational treasury implementation and has not been independently audited.

Before production deployment, consider:

* Independent smart-contract audit
* Multisig administration
* Timelocked administrative changes
* Emergency pause mechanism
* More comprehensive invariant testing
* Fuzz testing
* Formal verification of accounting invariants
* Handling of forced ETH transfers
* Operational key management

## Core Invariants

The contract is designed around these invariants:

```text
1. totalActiveShares == 10,000

2. Inactive members have share == 0

3. A payment uses shares from the current active member table

4. Withdrawals reduce the member's pending balance before transfer

5. Rounding remainder is stored in carriedRemainder

6. Distribution does not directly transfer ETH to members

7. Only cooperative administrators can change membership/share state
```

## Challenge Acceptance Mapping

| Acceptance Criterion   | Implementation                            |
| ---------------------- | ----------------------------------------- |
| Dynamic shares         | `members` mapping + `updateShares()`      |
| Current members only   | `active` flag checked during distribution |
| Admin-gated management | `COOPERATIVE_ADMIN_ROLE`                  |
| Pull payments          | `pendingWithdrawals` + `withdraw()`       |
| Remainder accounted    | `carriedRemainder`                        |
| Fixed total shares     | `TOTAL_SHARES = 10,000`                   |
| No double withdrawal   | Balance zeroed before transfer            |
| No credentials         | `.env` ignored and no secrets in source   |

## License

MIT
