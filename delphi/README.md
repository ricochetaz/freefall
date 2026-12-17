# Freefall Delphi client - stages 0-1

Windows client for the Freefall brain, written in Delphi 11.3 (VCL, Win64).
The brain stays the Python process in this repository; the client talks to it
over `ws://127.0.0.1:8765/v1/session` exactly as
`protocol/freefall-protocol.v1.json` defines. Full plan:
`C:\Users\<user>\.opencode\plan\freefall-delphi-client-plan.md` (stages 0-9).

Stage 0 delivered the seams only: protocol codec, transport seam with an
in-memory pair, backend interfaces with fake implementations, the DUnitX
suite, and a CLI harness. Stage 1 adds the live wire: a raw-socket WebSocket
transport (`Freefall.Transport.Socket.pas`) behind the same `IFFTransport`
seam, plus harness commands (`conn`, `livedemo`, `close`) that drive a dry-run
task against the Python fake brain. No screen capture, no UIA, no input
injection yet - those are later stages.

## Layout

| Path | What it is |
|---|---|
| `src\Freefall.Protocol.Types.pas` | Event names, directions, modes, capabilities, wire types |
| `src\Freefall.Protocol.Json.pas` | Payload field readers/writers on `TJSONObject` |
| `src\Freefall.Protocol.Schema.pas` | Hand-written mirror of the protocol schema, strict `additionalProperties: false` validation |
| `src\Freefall.Protocol.Envelope.pas` | The `{type, id, session, ts, data}` envelope: parse, validate, serialize, builders/readers |
| `src\Freefall.Protocol.Media.pas` | 13-byte `>BdI` binary frame header (kind, ts f64 BE, seq u32 BE) + PCM16 helpers |
| `src\Freefall.Transport.pas` | `IFFTransport` seam, `FFMakeMemPair` (two in-memory endpoints), loopback URL guard |
| `src\Freefall.Transport.Socket.pas` | Live transport: raw TCP + hand-rolled RFC 6455 handshake/framing behind `IFFTransport` |
| `src\Freefall.Transport.WinHttp.pas` | Earlier WinHTTP attempt; kept for reference only - nothing references or compiles it |
| `src\Freefall.Backend.pas` | `ICapture/IAx/IInput/IProbe/...` interfaces and shared record types |
| `src\Freefall.Backend.Fakes.pas` | Fake backends for tests (port of `clients/core/src/fakes.rs`), fixed JPEG fixture |
| `src\Freefall.Plan.pas` | Planner types: held-key tracker, planned events |
| `src\Freefall.Privacy.pas` | `TFFTargetBinding` (pid + start time), capture plan types |
| `test\` | DUnitX suite (8 fixtures) |
| `harness\FreefallConsole.dpr` | CLI harness: mem-pair + fake backends, plus live `conn`/`livedemo` |
| `tools\fix-encoding.ps1` | Encoding normalizer (see conventions below) |

## Build and test

Requires Delphi 11.3 (Studio 22.0) and DUnitX sources.

```
build.cmd     -> bin\FreefallConsole.exe   (dcu\win64\*.dcu)
test.cmd      -> bin\tests\FreefallTests.exe, then runs it
```

`test.cmd` reads `DUNITX` for the DUnitX source folder (default in the file:
`T:\GIT\ntbysrc_xe\Tools\CodeAnalyzer.SIM\DunitX`); override the environment
variable if your checkout lives elsewhere. The full suite is 58 tests.

## Harness

```
bin\FreefallConsole.exe            interactive REPL
bin\FreefallConsole.exe demo       scripted stage-0 round trip
bin\FreefallConsole.exe conn ws://127.0.0.1:8765/v1/session    (stage 1: live connect)
bin\FreefallConsole.exe livedemo [ws-url]  (stage 1: live dry-run; url optional)
bin\FreefallConsole.exe close      (stage 1: close the live connection)
bin\FreefallConsole.exe send session.create mode=dry-run
bin\FreefallConsole.exe recv --from b [--timeout ms]
bin\FreefallConsole.exe frame 7    fixture JPEG -> binary screen_frame on A
bin\FreefallConsole.exe meta 7     media.frame.meta on A
bin\FreefallConsole.exe inspect    fake backend state dump
```

Endpoint `A` is the console, `B` stands in for the brain; both live in one
process, so `send`/`frame` on A can be read back with `recv --from b`. The
`demo` command walks every stage-0 event: `session.create` -> `session.created`,
`input.text.append`, `computer.command.results`, fake input post/hold/release,
a binary `screen_frame` plus `media.frame.meta`, and the scripted brain frames
`say`, `computer.commands`, `task.updated`, `computer.label.updated`, `error`.

Any command also works as a one-shot argument line (`FreefallConsole.exe demo`
above), but the live connection only lives inside one process: run `conn`,
`livedemo`, `close` as lines of a single REPL session (or hand the URL to
`livedemo`, which self-connects).

## Stage 1: live verification against the fake brain

Start the brain from the repo root (Python with `websockets` installed; the
tree stays read-only):

```
$env:PYTHONPATH = '<repo>\src'
python clients\scripts\fake_brain.py --data-dir <repo>\.scratch\fake-brain
```

It prints `PORT <n>` and serves until stdin closes. Then drive the client in
one REPL session:

```
conn ws://127.0.0.1:<n>/v1/session
livedemo
close
```

Expected trace, all verified against `fake:demo`:

- WebSocket handshake over raw TCP, `session.create` -> `session.created`.
- Synthetic fixture frame (1280x800 JPEG, 19952 bytes, `seq` strictly
  increasing) plus `media.frame.meta` accepted; the brain gates each turn on
  a fresh frame, so the frame must precede the text.
- `input.text.append` with "show me a dry run" triggers the scripted plan:
  `say`, `move 640 360`, `click 640 360`, `type "hello from Freefall"`,
  `done "dry run finished..."`.
- Every `computer.commands` round-trip replies with `computer.command.results`
  carrying `ok: true` and `observed.planned` (`via: "dry-run"`).
- `task.updated` reaches `state: done`; the harness prints
  `live demo complete: task reached its end state`.

The wire layer is raw TCP + hand-rolled RFC 6455 (see the header comment of
`src\Freefall.Transport.Socket.pas`): the WinHTTP upgrade path is dead on this
machine (option 114 -> error 87 for every buffer shape), so the handshake and
masked framing are implemented directly. Frames the client sends are always
masked; pings are answered with pongs; fragmented messages are reassembled up
to the brain's 8 MiB cap; all inbox access and socket writes go through one
critical section shared with the reader thread.

## Conventions

- Encoding: `.pas`, `.dpr`, `.sql`, `.md` are UTF-8 **with BOM**, CRLF;
  `.cmd`, `.ps1`, `.psm1`, `.inc` are ASCII **without BOM**, CRLF. Run
  `tools\fix-encoding.ps1` from this folder after editing source files -
  editors and tools routinely strip the BOM.
- `Session`/`Plan` code never calls Win32 directly, only through the backend
  interfaces; every decision is testable headless against the fakes.
- Tests are DUnitX; fixtures are registered explicitly in
  `test\FreefallTests.dpr`. In assertions prefer
  `Assert.IsTrue(Length(X) = N)` over `Assert.AreEqual(N, Length(X))` -
  the generic-inference form fails to compile (E2532).
- Units do not re-export: a type from `Freefall.Protocol.Types` used in a
  unit that also needs it must list that unit in its `uses` clause.
- The schema table in `Freefall.Protocol.Schema.pas` must stay in lockstep
  with `protocol/freefall-protocol.v1.json`: unknown fields are errors,
  required fields are required, enumerations are checked.
- Character constants: decimal (`#13#10`) or `$`-prefixed hex (`#$0D#$0A`)
  only. A bare `#0D` lexes as `#0` plus a stray `D` and dies with E2066
  "missing operator or semicolon" - this cost hours in the handshake builder.
- Array types in subprogram parameter/result positions need a named type
  (`TFFMaskKey = array[0..3] of Byte`); inline `array[0..N] of Byte` in a
  signature is rejected with E2029 even though `var` blocks accept it.

## Stage 0 event coverage (first protocol check)

`session.create` -> `session.created`; `input.text.append`; `computer.commands`;
`computer.command.results`; `media.frame.meta`; `say`; `task.updated`;
`computer.label.updated`; `error`. Binary frames carry the 13-byte header with
kind 1 (`screen_frame`, JPEG, client -> brain).

Everything else - real screen capture, UIA access to the focused element,
input injection, background/drive/guide modes, the tray UI - is a later
stage per the plan. The transport seam (`IFFTransport`) means none of that
touches the wire code: stage-1 session logic already works unchanged over a
real socket or over the in-memory pair.