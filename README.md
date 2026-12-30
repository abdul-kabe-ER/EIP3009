# 13 — EIP-3009 Transfer With Authorization

## What is the topic?
EIP-3009 is a standard for **gasless transfers** of ERC-20 tokens (USDC uses
it). The token holder does not send a transaction themselves; instead, they
**authorize** a transfer off-chain with an EIP-712 signature, and any third
party (a relayer / facilitator) submits that signature on-chain to execute the
transfer. The relayer pays the gas, and the holder does not even need to have
ETH. This is the mechanism behind payment protocols such as x402.

Every authorization contains `from, to, value, validAfter, validBefore, nonce`
(a random `bytes32`), along with the holder's EIP-712 signature over it.

## How does the contract work?
`src/EIP3009Token.sol` is a minimal ERC-20 (`Saylani USD / sUSD`, 18 decimals)
that also includes the EIP-3009 functions:

- `transferWithAuthorization(from, to, value, validAfter, validBefore, nonce, v, r, s)` —
  anyone can submit this. It checks the time window
  (`validAfter < now < validBefore`), that the nonce has not been used before
  (`authorizationState[from][nonce]`), and that the signer recovered with
  `ecrecover` is `from`. It then marks the nonce as used and performs the
  transfer. There is also an overload that takes a single `bytes signature`.
- `receiveWithAuthorization(...)` — the same, except that only the payee
  (`msg.sender == to`) can submit it. This prevents front-running: nobody can
  pick up the signature and execute it first.
- `cancelAuthorization(authorizer, nonce, v, r, s)` — the holder can send a
  signed cancellation to permanently disable an unused authorization.
- `DOMAIN_SEPARATOR()` and `hashTransferWithAuthorization` /
  `hashReceiveWithAuthorization` / `hashCancelAuthorization` — the EIP-712
  domain (name, version, chainId, contract) and digest helpers for each type,
  so that the wallet/test signs exactly what the contract verifies.
- Events: `AuthorizationUsed`, `AuthorizationCanceled` (in addition to the
  ERC-20 `Transfer`/`Approval` events).
- Custom errors: expired, not-yet-valid, already-used, invalid signature,
  caller-must-be-payee, and others.

## How to run the tests?
```bash
cd 13-eip3009
forge test        # all tests
forge test -vv    # with full detail
```
The tests sign Alice's authorization with `vm.sign`, have a relayer submit it,
and check all cases: replay / expired / not-yet-valid / incorrect signature /
receive front-running / cancel. The time window is tested with `vm.warp`. No
external library is used.

Deploy script: `script/DeployEIP3009Token.s.sol`
```bash
forge script script/DeployEIP3009Token.s.sol --rpc-url <RPC_URL> --broadcast
```

## Viva / testing questions and answers

**1. What is the benefit of EIP-3009, and how does it differ from a regular
`transfer`?**
In a regular transfer, the holder has to send the transaction themselves and
pay the gas. With EIP-3009, the holder only signs; the relayer sends the
transaction. The payment works even if the holder has no ETH — these are
gasless payments.

**2. Why is the nonce a random `bytes32` instead of sequential?**
So that the holder can sign several authorizations at the same time and they
can be executed in any order. With a sequential nonce, one stuck authorization
would block all the rest. `authorizationState[from][nonce]` tracks whether
each nonce has been used (replay protection).

**3. What do `validAfter` and `validBefore` do?**
They define the authorization's time window. If
`block.timestamp <= validAfter`, it reverts as not-yet-valid, and if it is
`>= validBefore`, it reverts as expired. This prevents old signed
authorizations from staying valid forever.

**4. Why is `receiveWithAuthorization` separate?**
To prevent front-running. Anyone can submit `transferWithAuthorization`, so a
third party could see the signature and execute it first (the money would still
go to the correct `to`, but the payee's flow could be disrupted). In the
receive version, only the payee themselves can submit it.

**5. How is an authorization cancelled?**
The holder sends an EIP-712 signature over
`CancelAuthorization(authorizer, nonce)`. The contract marks the nonce as
used, after which even the original transfer signature reverts with
`AuthorizationAlreadyUsed`.
