# Replacing IB Gateway with a Rust implementation

## Goal

Replace the Java-based IB Gateway entirely. The deliverable is a Rust process
that:

1. Listens on the standard TWS API socket (4001/4002 today) so unmodified
   client libraries keep working.
2. Authenticates directly to Interactive Brokers' backend servers using the
   same protocol the Java gateway speaks upstream.
3. Routes messages between the two — no JVM, no IBC, no Xvfb.

This document is the plan to get there. It is intentionally phased because
the upstream protocol is undocumented, TLS-encrypted, and proprietary; the
realistic timeline is months, not weeks.

## Risks to acknowledge before starting

- **License / ToS.** The IB API license and TWS license terms almost
  certainly prohibit reimplementing the gateway. DMCA §1201(f) (US) and EU
  Directive 2009/24/EC art. 6 carve out reverse engineering for
  interoperability, but the protections are narrow. This work assumes the
  owner of the account accepts that risk.
- **Account safety.** IB fingerprints connections; an unrecognized client
  pattern can get the account flagged or frozen. Do all development against
  a **dedicated throwaway paper account**. Never point the Rust gateway at
  a funded live account until the protocol model is byte-stable in shadow
  mode for weeks.
- **Auth secrets.** Capture sessions will touch IBKR credentials. Treat the
  capture host like production: full-disk encryption, no shared volumes,
  scrub pcaps before committing.
- **2FA scope.** First-pass target is accounts that can disable 2FA on the
  paper login. IBKey/SMS/RSA card flows are added later.
- **Protocol drift.** IB ships gateway updates monthly. Pin a single
  gateway build (start with 10.45.1f from the gnzsnz image) for the entire
  reverse-engineering phase. Version detection comes after the core works.

## What already exists (and what doesn't)

- `gnzsnz/ib-gateway-docker` — gateway 10.45/10.46 + IBC 3.23 under Xvfb.
  We'll fork it to add capture tooling. Useful for the duration of RE; thrown
  away once the Rust gateway works.
- `IbcAlpha/IBC` — Swing-UI automator (clicks the login button, dismisses
  dialogs). We only need IBC long enough to keep capture sessions alive
  unattended. Not reimplemented.
- `saltzmanjoelh/ibapi` — Python TWS API *client*. Confirms scope, gives us
  a reference decoder for the downstream protocol, but is not Rust and is
  not the gateway. No code to reuse directly.
- **Nothing public** for the upstream gateway↔IB-servers protocol. That's
  the work.

## Phases

### Phase 0 — Lab setup (1–2 weeks)

Goal: a hermetic, reproducible capture rig.

- Fork `gnzsnz/ib-gateway-docker`. Pin IB Gateway 10.45.1f, IBC 3.23.
- Add to the image: `tshark`, `tcpdump`, a custom Java agent JAR (Phase 2),
  and a `/captures` bind mount.
- Provision a **dedicated paper trading account** with 2FA disabled if
  possible. Store credentials in `sops`-encrypted env file, never in the
  image.
- Set up a capture host (Linux VM, no other workloads) with Wireshark,
  `mitmproxy`, full-disk encryption.
- Write a `make capture SESSION=<name> ACTION=<script>` harness that:
  starts pcap → starts gateway → runs a scripted client action → stops
  everything → archives pcap + plaintext log + javaagent log under
  `captures/<name>/`.

Done when: we can run `make capture SESSION=baseline-login ACTION=noop`
and get a reproducible archive on disk.

### Phase 1 — Downstream protocol in Rust (3–4 weeks)

This is the "easy" half and we need it regardless: the Rust gateway must
expose the TWS API socket to clients.

- Crate `ibg-wire`: framing codec (length-prefix v100+, NUL-separated ASCII
  fields), no I/O. Property-test round-trip against captured frames.
- Crate `ibg-msg`: typed request/response enums. Generate from a
  machine-readable spec under `specs/messages.yaml`, seeded from IB's
  open-source Java client (`EDecoder.java`, `EClient.java`) and
  cross-checked against the Python `ibapi` decoder.
- Crate `ibg-client`: full TWS API client. Talks to the real Java gateway
  during development. This is also our **differential oracle** for Phase 5
  — every downstream frame the Rust gateway emits must match what Java
  emits for the same upstream input.

Done when: `ibg-client` can drive the full action matrix (login, account
summary, market data L1+L2, historical bars, contract search, order
place/modify/cancel, bracket, OCA, options chain, scanner) against the
Java gateway with zero protocol errors.

### Phase 2 — Instrument the Java gateway (2–3 weeks)

We are **not** breaking TLS. We are reading the plaintext before it gets
encrypted, by instrumenting the JVM itself.

- Decompile gateway JARs with Vineflower + CFR. Identify:
  - `SSLEngine` / `SSLSocket` construction sites (TLS endpoints).
  - Message framing layer just above the socket.
  - Login / session-handshake call sites.
- Build a Java agent (`tools/javaagent/`, ByteBuddy) that hooks:
  - `SSLEngine.wrap(ByteBuffer, ByteBuffer)` — logs **plaintext outbound**.
  - `SSLEngine.unwrap(ByteBuffer, ByteBuffer)` — logs **plaintext inbound**.
  - Auth-related methods identified during decompile.
- Attach via `-javaagent:` in the docker image. Output one
  newline-delimited JSON file per session: `{ts, direction, bytes_b64}`.
- Cross-verify by also enabling `SSLKEYLOGFILE` (Java 17+) and decrypting
  the pcap in Wireshark — the two must agree byte-for-byte.

Done when: we can replay a captured session's plaintext from javaagent
output **and** from the pcap+keylog, and they match.

### Phase 3 — Map the upstream protocol (6–10 weeks)

The grind. For every observable action, run a differential capture:

1. Capture a **baseline** session (login, idle for N seconds, logout).
2. Capture a **probe** session that does exactly one extra thing
   (e.g. subscribe AAPL top-of-book; place a single limit order; cancel
   it; pull positions).
3. Diff the two byte streams. The delta is the upstream encoding of that
   one action.
4. Vary one parameter at a time (symbol, side, quantity, order type) to
   isolate field positions and encodings.
5. File the finding in `specs/upstream.md` with the raw bytes and an
   annotated breakdown.

Action matrix to grind through:

- Auth: initial handshake, session-token exchange, heartbeat, reconnect,
  logout, 2FA challenge/response (later).
- Account: summary, positions, portfolio updates, P&L, multi-account.
- Market data: L1 top-of-book, L2 depth, snapshots, frozen, delayed,
  historical bars (each bar size), real-time bars, tick-by-tick.
- Contracts: search, details, option chain, bond search.
- Orders: market, limit, stop, stop-limit, trailing, bracket, OCA,
  attached, what-if. Lifecycle: ack, fill, partial fill, reject, modify,
  cancel.
- Reference: server time, bulletins, news, fundamentals, scanner.
- Edge cases: rate-limit responses, error frames, malformed-request
  responses.

Build `ibg-capture` (Rust binary): consumes javaagent JSON logs, emits
a structured trace. Becomes the test fixture format for Phase 5.

Done when: every action in `ibg-client`'s test suite has a corresponding
documented upstream trace, and the trace format is stable enough to use
as a regression fixture.

### Phase 4 — Formalize the protocol model (2 weeks, overlaps Phase 3)

- `specs/upstream.md` — prose description of the wire format: TLS setup,
  framing, message header layout, field encoding, state machine.
- `specs/upstream-messages.yaml` — machine-readable catalog: message ID
  → name → field list → types.
- Generate `ibg-upstream-msg` (Rust types + codec) from the YAML, same way
  `ibg-msg` is generated. Round-trip every captured frame.

Done when: every byte in every captured upstream trace decodes cleanly to
a typed message and re-encodes back to the original bytes.

### Phase 5 — Build the Rust gateway (4–6 weeks)

Crate layout:

```
crates/
  ibg-wire/        # downstream (TWS API) codec — Phase 1
  ibg-msg/         # downstream messages — Phase 1
  ibg-client/      # downstream client (also: differential oracle) — Phase 1
  ibg-upstream/    # upstream TLS transport + auth + session
  ibg-upstream-msg/# upstream messages — Phase 4
  ibg-gateway/     # the replacement: downstream listener ↔ upstream session
  ibg-fuzz/        # differential fuzz: Rust gateway vs Java gateway
  ibg-capture/     # plaintext-log → trace tooling — Phase 3
tools/
  javaagent/       # Java sources for the instrumentation agent
  docker/          # capture-enabled gateway image
specs/
  downstream.md    downstream-messages.yaml
  upstream.md      upstream-messages.yaml
```

Build order inside `ibg-gateway`:

1. Upstream TLS transport (`rustls` or `native-tls`; verify cert chain
   matches what Java pins).
2. Upstream auth state machine (login → session token → ready).
3. Upstream framing + heartbeat.
4. Downstream listener accepting TWS API clients (reuse `ibg-wire`).
5. Router: translate each downstream request into one or more upstream
   messages; demux upstream responses back to the originating client.
6. Reconnect / failover / backpressure.

### Phase 6 — Validation (3–4 weeks, ongoing)

- **Replay tests.** For every captured Phase 3 trace, feed the upstream
  side to a mocked IB server and assert the Rust gateway emits identical
  downstream bytes to the Java gateway for the same trace.
- **Shadow mode.** Run Java gateway and Rust gateway side-by-side with
  the same paper credentials. `ibg-fuzz` connects one `ibg-client` to
  each, issues identical requests, diffs responses. Tick-for-tick equality
  on market data; semantic equality on orders.
- **Soak.** Two weeks unattended against paper account: open during market
  hours, market data flowing, periodic small orders. Track reconnects,
  protocol errors, memory, latency vs. Java baseline.

Done when: zero diffs in shadow mode for one full trading week, soak
test green, and we can stop the Java gateway entirely and run a
realistic strategy against the Rust gateway for a week without
intervention.

### Phase 7 — Production hardening (open-ended)

- Cert pinning matching IB's pins.
- Observability: structured logs, metrics, message-level tracing.
- Multi-region failover (IB has multiple gateway endpoints).
- 2FA flows (IBKey push, SMS, RSA card).
- Version detection + multi-version protocol support so we're not pinned
  to one gateway build forever.

## What to build first this week

If approved, immediate next steps before any reverse engineering:

1. Scaffold the Cargo workspace with the crate layout above (empty crates,
   CI green).
2. Fork `gnzsnz/ib-gateway-docker` into `tools/docker/` and add the
   `/captures` mount + tshark.
3. Stub the Java agent (`tools/javaagent/`) with a no-op `premain` and
   wire `-javaagent:` into the docker entrypoint — proves the
   instrumentation path before we write any hooks.
4. Open a paper account, store credentials via `sops`.

After that, Phase 1 (downstream Rust client) and Phase 2 (javaagent
hooks) can proceed in parallel — they share no code and unblock Phase 3
together.

## Open questions to revisit before Phase 3

- Is the upstream protocol stable enough across gateway minor versions
  that one capture campaign is reusable, or do we re-capture per release?
  (Answered by spot-diffing 10.45.1f vs 10.46.1g captures during Phase 2.)
- Does IB's backend behave differently for connections originating from
  AWS/datacenter IPs vs residential? Capture from both during Phase 3.
- 2FA: is there a non-interactive account class (FA sub-account?
  institutional?) we can use for unattended capture, or do we accept a
  human-in-the-loop for every Phase 3 session?
