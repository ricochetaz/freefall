# Freefall Delphi client - stage 0 scaffold

Windows client for the Freefall brain, written in Delphi 11.3 (VCL, Win64).
The brain stays the Python process in this repository; the client talks to it
over `ws://127.0.0.1:8765/v1/session` exactly as
`protocol/freefall-protocol.v1.json` defines. Full plan:
`C:\Users\<user>\.opencode\plan\freefall-delphi-client-plan.md` (stages 0-9).

Stage 0 delivers the seams only: protocol codec, transport seam with an
in-memory pair, backend interfaces with fake implementations, the DUnitX
suite, and a CLI harness. No sockets, no screen capture, no input injection.

## Layout

| Path | What it is |
|---|---|
| `src\Freefall.Protocol.Types.pas` | Event names, directions, modes, capabilities, wire types |
| `src\Freefall.Protocol.Json.pas` | Payload field readers/writers on `TJSONObject` |
| `src\Freefall.Protocol.Schema.pas` | Hand-written mirror of the protocol schema, strict `additionalProperties: false` validation |
| `src\Freefall.Protocol.Envelope.pas` | The `{type, id, session, ts, data}` envelope: parse, validate, serialize, builders/readers |
| `src\Freefall.Protocol.Media.pas` | 13-byte `>BdI` binary frame header (kind, ts f64 BE, seq u32 BE) + PCM16 helpers |
| `src\Freefall.Transport.pas` | `IFFTransport` seam, `FFMakeMemPair` (two in-memory endpoints), loopback URL guard |
| `src\Freefall.Backend.pas` | `ICapture/IAx/IInput/IProbe/...` interfaces and shared record types |
| `src\Freefall.Backend.Fakes.pas` | Fake backends for tests (port of `clients/core/src/fakes.rs`), fixed JPEG fixture |
| `src\Freefall.Plan.pas` | Planner types: held-key tracker, planned events |
| `src\Freefall.Privacy.pas` | `TFFTargetBinding` (pid + start time), capture plan types |
| `test\` | DUnitX suite (8 fixtures) |
| `harness\FreefallConsole.dpr` | CLI harness over the mem-pair and fake backends |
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

## Stage 0 event coverage (first protocol check)

`session.create` -> `session.created`; `input.text.append`; `computer.commands`;
`computer.command.results`; `media.frame.meta`; `say`; `task.updated`;
`computer.label.updated`; `error`. Binary frames carry the 13-byte header with
kind 1 (`screen_frame`, JPEG, client -> brain).

Everything beyond the seams - WebSocket transport, real capture, UIA, input
injection, GUI - is later stages per the plan.