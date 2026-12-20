# AGENTS - working rules for this Delphi tree

Read this before editing anything under `delphi/`.

## Scope

- Work stays inside `T:\GITHUB\freefall\delphi\`. Never modify `protocol/`,
  `clients/`, or the Python trees; they are reference and source of truth.
- The protocol source of truth is `protocol/freefall-protocol.v1.json`.
  `src\Freefall.Protocol.Schema.pas` mirrors it; keep them in lockstep.

## Toolchain

- Delphi 11.3 (Studio 22.0), Win64, dcc64. Scripts: `build.cmd`, `test.cmd`
  in this folder. They call `rsvars.bat` from `%ProgramFiles(x86)%\Embarcadero\Studio\22.0\bin`.
- Tests need DUnitX sources (`DUNITX` env var, default
  `T:\GIT\ntbysrc_xe\Tools\CodeAnalyzer.SIM\DunitX`).
- The shell in this workspace is PowerShell: `%VAR%` does not expand there;
  use `$env:VAR` and `$LASTEXITCODE`.

## Encoding (hard rules)

- `.pas`, `.dpr`, `.sql`, `.md`: UTF-8 **with BOM**, CRLF.
- `.cmd`, `.ps1`, `.psm1`, `.inc`: ASCII, **no BOM**, CRLF.
- After any edit to a source file, run `tools\fix-encoding.ps1` from `delphi\`;
  editors and some tools strip the BOM. Verify with a byte check before
  committing if in doubt.

## Code rules

- `Session` and `Plan` logic never calls Win32 directly - only through the
  backend interfaces (`Freefall.Backend.pas`). Tests run against the fakes in
  `Freefall.Backend.Fakes.pas`; keep that property when adding features.
- Units do not re-export. If a unit needs a type declared in
  `Freefall.Protocol.Types` (e.g. `TFFStringArray`), list that unit in `uses`.
- Strict envelope validation: brain-to-client frames require `id`, `session`,
  `ts`; unknown data fields are errors (`additionalProperties: false`).

## Testing rules

- DUnitX; register each fixture explicitly with `TDUnitX.RegisterTestFixture`
  in `test\FreefallTests.dpr` (both `{$STRONGLINKTYPES ON}` and explicit
  registration). Test method names must not clash with Freefall unit symbols.
- Use `Assert.IsTrue(Length(X) = N)` instead of `Assert.AreEqual(N, Length(X))`
  - integer literals need no generic inference and E2532 disappears.
- After changing `src\`, rerun the full suite via `test.cmd`; it must stay at
  zero failures. The suite currently has 125 tests in 14 fixtures.

## Harness notes

- `harness\FreefallConsole.dpr` runs entirely on `FFMakeMemPair` + fake
  backends: endpoint A is the console, B stands in for the brain.
- Anything sent on A is read back with `recv --from b`; envelope builders
  for brain frames fill `id`/`session`/`ts` automatically.
- Smoke sequence after protocol changes: `build.cmd`, `test.cmd`, then
  `bin\FreefallConsole.exe demo` (must print no "validation rejected" lines).