# CONTINUE --- рабочий handoff (этап 6: HEAD 8a1fd7f; все pure-машины + VCL-shell закоммичены;
#   Bridge-роутер + buildgui.cmd ждут коммита; Suite 241/241; bin\FreefallGUI.exe собирается)
#Suite 241/0/0 green. Закоммичено: BrainProcess+persist (91409d7), Test.TaskBook+dpr (18fa6b6),
#   buddy-dpr (1e782c5), и 8a1fd7f «stage-6 GUI shell» = Confirm/Onboarding/TaskBook/Buddy/Popover
#   (юниты+фикстуры) + PopoverForm + gui\FreefallGUI.dpr + правка dpr (6 фикстур).
#   НЕ закоммичено: Freefall.UI.Bridge.pas + Test.Bridge.pas + правка dpr (7-я фикстура),
#   и buildgui.cmd (осиротел от рецепта GUI-shell --- в 8a1fd7f не вошёл).

Temporary note for continuing in a new session. Workspace: `T:\GITHUB\freefall`,
editable tree: only `delphi\`. `clients\`, `protocol\`, Python --- read-only reference.
Full plan: `C:\Users\KompAZ\.opencode\plan\freefall-delphi-client-plan.md` (stages 0-9).

## Текущее состояние

- Ветка `main`, HEAD `8a1fd7f` «SIM: stage-6 GUI shell: VCL popover form + tray entry».
  Этот коммит закрыл и «commit-2» (pure-машины), и «commit-3» (GUI-shell) разом: в нём
  Confirm/Onboarding/TaskBook/Buddy/Popover (src+фикстуры), PopoverForm.pas,
  gui\FreefallGUI.dpr и правка dpr (регистрация 6 фикстур). Дыра HEAD-ого dpr закрыта.
- ВАЖНО: `delphi\buildgui.cmd` НЕ вошёл в 8a1fd7f (остался untracked) --- осиротевший от
  рецепта GUI-shell. Либо закоммитить отдельно, либо решить, нужен ли он (собирает
  bin\FreefallGUI.exe; форма компилируется и без него через build.cmd? НЕТ --- GUI-сборка
  только через buildgui.cmd). Пользователь decides.
- Suite: **241 тест / 241 PASS / 0 FAIL / 0 errors** (лог `%TEMP%\fftest_bridge.log`):
  +10 = Bridge-роутер (чистый headless-мост между живой сессией и поповером: task.updated ->
  TaskBook, label -> Buddy, say -> очередь, ask-очередь, статусное слово). Ранее: +13 Popover,
  +12 TaskBook, +9 Buddy.
  `build.cmd` прошёл, `bin\FreefallConsole.exe demo` чистый («demo done», «validation
  rejected» = 0). `buildgui.cmd` собирает `bin\FreefallGUI.exe` (0 ошибок) --- VCL-форма
  + трей поверх готовых юнитов.
- persist onboarding-шага (поле `OnboardingStep` + ключ `onboarding_step=` в `[session]`)
  уже в HEAD (входил в 91409d7 вместе с Settings).
- CONTINUE.md --- untracked, НЕ коммитить (правило).

## Закоммичено: BrainProcess (91409d7)

Этап 6, часть 2 --- порт `clients\windows\src\brain.rs` ЗАВЕРШЁН и в HEAD:

- `delphi\src\Freefall.UI.BrainProcess.pas` --- новый юнит, компилируется чисто
  (0 ошибок/предупреждений). Логика выверена вручную: bundled-python layout, args
  (`-I -B -m freefall.cli serve --host H --port P`, 9 аргументов), loopback-URL parse,
  decision-таблица, error-text билдеры --- каждый ассерт теста сверен с телом юнита.
- `delphi\test\Test.BrainProcess.pas` --- фикстура `TBrainProcessTests`, 12 тестов,
  все зелёные.
- `delphi\test\FreefallTests.dpr` --- фикстура зарегистрирована после `TCredentialTests`.
- Сюита 172/172 green, `build.cmd` ок, demo чистый. Энкодинг нормализован.

Предложенное сообщение (история; фактически пользователь закоммитил своим текстом):

```
SIM: stage-6 brain: port of clients\windows\src\brain.rs -> Freefall.UI.BrainProcess.pas

Bundled-python brain lifecycle for the Delphi client: TFFStartedBrain.Start spawns
python -I -B -m freefall.cli serve on a captured stdout/stderr pair (inheritable
pipes + CreateProcessW via GetProcAddress), waits up to 60s for the TCP listen,
polls every 200ms, keeps the last 200 output lines, and reports precise failures
(exit code / zero output / timeout). Env block strips FREEFALL_OWNER_TOKEN and
forces FREEFALL_EXIT_WITH_APP=1; loopback URL is ws://host:port/FF_ENDPOINT_PATH.
12 DUnitX tests cover arg parity, env, URL, lifecycle and the error builders.
```

Паритет-заметки (реализовано, не пересматривать): START_WAIT=60s, poll 200ms, KEEP=200
строк, CR срезается (cmd.exe шлёт CRLF), «exit code N» (unix-«signal»-ветки нет),
empty output => « It printed nothing.», иначе « Its output:» + по строке «brain: ...» (LF);
CreateProcessW только через GetProcAddress; env: убить FREEFALL_OWNER_TOKEN, форсировать
FREEFALL_EXIT_WITH_APP=1; URL: только ws://, host loopback, путь = FF_ENDPOINT_PATH,
порт обязателен, без креденшелов; localhost->127.0.0.1, [::1]->::1.

## Confirm-flow (закоммичено в 8a1fd7f)

Этап 6, часть 3 --- порт confirm-state-machine (`BuddyModel.Confirm` +
`ClientSession.confirmWait`), headless, без Win32/UI:

- `delphi\src\Freefall.UI.Confirm.pas` --- `TFFConfirmFlow` (Request/Remaining/Hover/
  Answer/PollDue); hover ставит таймер на паузу; approve внутри settle-окна 0.5 s ->
  cfeSettleIgnored; deny всегда считается; expire = отказ. `FFConfirmWait` клампит как
  Swift-версия (NaN/Inf/<=0 -> fallback на кап 10 s); `FFIsFinite` читает экспоненту из
  бит-паттерна целочисленной маской --- FP-ловушки исключены.
- `delphi\test\Test.ConfirmFlow.pas` --- фикстура `TConfirmFlowTests`, 12 тестов.
- `delphi\test\FreefallTests.dpr` --- регистрация `TConfirmFlowTests` после
  `TBrainProcessTests` уже в HEAD; правка work-дерева сейчас добавляет только шестую
  (popover) регистрации.

## Onboarding (закоммичено в 8a1fd7f)

Этап 6, часть 3b --- чистый порт `app/Sources/FreefallCore/Onboarding.swift`, headless
(без Win32/диска/часов):

- `delphi\src\Freefall.UI.Onboarding.pas` --- `TFFOnboardingFlow` (Step/Seen/Finished/
  Position/CanGoBack/CanSkip/SkipTarget/CanContinue/CanFinish/CanEnter/MaySend/Back/Next/
  Skip + класс-функции WalkedTo/Resume); хелперы FFStepName/FFStepKey/FFStepIsGate/
  FFStepFromKey/FFStepTabNumber + FFPermissionFocusRows. Семантика один-к-одному:
  share-гейт не проходит без consent; permissions-страница «складывается», если все
  гранты уже выданы (считается Seen); Skip садится на следующий гейт или на practice;
  Resume переигрывает сохранённую страницу теми же гейтами (без consent останавливается
  на disclosure).
- `delphi\test\Test.Onboarding.pas` --- фикстура `TOnboardingTests`, 12 тестов.
- `delphi\test\FreefallTests.dpr` --- регистрация `TOnboardingTests` после
  `TConfirmFlowTests`.

## Popover-презентер (закоммичено в 8a1fd7f)

Этап 6, часть 4 --- чистый presenter-слой поповера (headless, без VCL/Win32):

- `delphi\src\Freefall.UI.Popover.pas` --- режимы: 4 wire-слова InputMode +
  titles/notes (Components.swift), fallback drive->background без consent
  (AppState.driveConsent didSet), статусное слово заголовка (PopoverView.statusText:
  connection-слова, либо buddy-слово; idle -> "Ready"), строки Recent (landed =
  state 'done'; ступенчатый duration как formatDuration; ago: m/h/weekday).
  Время квантуется до целых миллисекунд (Round(S*1000)/1000) перед усечением ---
  двоичная пыль TDateTime не сдвинет отображаемую секунду.
- `delphi\test\Test.Popover.pas` --- фикстура `TPopoverTests`, 13 тестов.
- `delphi\test\FreefallTests.dpr` --- шестая регистрация `TPopoverTests`
  (вошла в 8a1fd7f).

## Bridge-роутер сессии (ГОТОВ; новый коммит, рецепт выше)

Этап 6, часть 3c --- чистый headless-мост между живой сессией и поповер-состоянием,
зеркало wiring-а `AppState.swift` (`s.events.task/.label/.say`):

- `delphi\src\Freefall.UI.Bridge.pas` --- `TFFBridge`: `ApplyTaskUpdated` парсит кадр
  (`FFReadTaskUpdated`) и кладёт запись в `TFFTaskBook` под ключом «`<session>/<task>`»
  (wire-слово состояния через `FFTaskStateWord`, режим сессии, ANow штампует старт/
  конец); `ApplyLabelUpdated` -> `TFFBuddyState` (where-маппинг); `ApplySay` собирает
  строки (последняя -- `LastSaid`); `SetConnection`/`SetMicrophoneOpen`/`SetBuddyState`;
  `StatusWord` = `FFStatusWord` (connection-слово, либо buddy display-слово / «Ready»);
  ask-очередь `EnqueueAsk` (trim, пустые игнорируются) / `HasPending` / `FlushPending`.
  Чистый: protocol-reader'ы, ни Win32/VCL --- headless, тестируется на синтетических
  Envelope'ах.
- `delphi\test\Test.Bridge.pas` --- фикстура `TBridgeTests`, 10 тестов.
- `delphi\test\FreefallTests.dpr` --- седьмая регистрация `TBridgeTests` после
  `TPopoverTests` (правка work-дерева; войдёт в новом bridge-коммите).

Примечание: `TFFClient.HandleOne` сейчас игнорирует `task.updated` bao `computer.label.updated`
(строка 635 «ignored like BrainEvent::Other»); Bridge --- это отдельный слой маршрутизации,
который будет питаться из живого Pump когда форма подключится к сессии (см. «Что осталось»).

Порядок: commit-2 (pure-машины) и commit-3 (GUI-shell) УЖЕ закоммичены одним коммитом
`8a1fd7f` «SIM: stage-6 GUI shell: VCL popover form + tray entry» --- в нём Confirm/Onboarding/
TaskBook/Buddy/Popover (src+фикстуры) + PopoverForm + gui\FreefallGUI.dpr + правка dpr.
Дыра HEAD-ого dpr закрыта. Единственное, что не вошло: `buildgui.cmd` (оставлен untracked).

ОСТАЁТСЯ ОДИН коммит --- Bridge-роутер (+ правка dpr на 7-ю фикстуру):
   `git add delphi\src\Freefall.UI.Bridge.pas delphi\test\Test.Bridge.pas delphi\test\FreefallTests.dpr`
   затем `git commit` с сообщением:

```
SIM: stage-6 live wiring (1/2): session bridge router

Freefall.UI.Bridge is the pure, headless router between a live session and the
popover state, mirroring AppState.swift's event wiring (s.events.task/.label/.say):
ApplyTaskUpdated parses a task.updated frame with the protocol reader and lands it
in the TFFTaskBook under "<session>/<task id>" (wire state word, session mode, start/
end stamps); ApplyLabelUpdated collapses computer.label.updated onto the buddy state;
ApplySay collects say lines; the ask queue (EnqueueAsk/FlushPending) holds request
text typed before connect; StatusWord composes the connection word and the buddy
display word. No Win32, no VCL --- tested against synthetic envelopes. Suite 231 ->
241 (+10: bridge), all headless green.
```

## Что осталось сделать по плану (приоритет)

### Этап 6 (GUI) --- начат; осталось:

1. **BrainProcess** --- ГОТОВО (закоммичено, 91409d7).
2. **Confirm state machine** --- ГОТОВО (коммит 2; Suite +12).
3. **Onboarding state machine** --- ГОТОВО (коммит 2 или 3; Suite +12).
4. **App wiring: tray / popover** --- VCL-shell ГОТОВ (`src\Freefall.UI.PopoverForm.pas` +
   `gui\FreefallGUI.dpr` + `delphi\buildgui.cmd`): форма рендерит PurePopover-машину
   (режимы/consent-fallback/статусное слово/Recent-строки), трэй-клик toggles поповер у
   нижнегоправого угла work-area, settings.ini Round-trip через FFLoad/FFSaveSettingsFile.
   Чистый роутер сессии ГОТОВ (`src\Freefall.UI.Bridge.pas`, +10 тестов): task.updated ->
   TFFTaskBook, computer.label.updated -> TFFBuddyState, say -> очередь, ask-очередь,
   статусное слово. Осталось только привязать Bridge+форму к живому Connect/session
   (TFFClient + Pump/Start в потоке, Ask -> task request, refresh формы). GUI-reference:
   `app\Sources\FreefallApp\PopoverView.swift` + `AppState.swift`. Persist onboarding-шага
   ЗАКРЫТ (settings.ini, в 91409d7).
   Success-критерий stage-6: полный цикл query->confirm->execute->reply против
   живого brain.
5. **Живая верификация CredMan / drive** --- реальный Credential Manager round-trip и
   Drive на реальном окне (Notepad) --- автоматика не покрывает настоящий SendInput.

Остался один ручной хвост этапа 4 (п.1(a)): живая Drive-верификация на окне.

### Этап 7 --- Overlay/Guide/ink: GDI+, layered-окно, `ink.draw`/`draw.event`.
### Этап 8 --- Голос: WASAPI, `audio_in` (kind=2) + `input.audio.end`, `voice_out` (kind=3).
### Этап 9 --- доп.: routines, `copy X Y W H` -> PNG, `answer.insert`, `memory.set`.

Готово целиком: этап 0, этап 1, этап 3 + safety + петля сессии + захват + full-screen DXGI +
Private PrintWindow-композит + parity displays + stage-4 input helpers + stage-4 wiring +
stage-5 целиком (Uia goldens, Win.Ax, wiring Runner/Client, ax.query fresh-read, element
actions, background input, stale_target) + stage-6 часть 1 (settings/credentials, 300248f) +
stage-6 часть 2 + persist (BrainProcess и onboarding-step в settings.ini, 91409d7) +
stage-6 часть 3a/3b (confirm-flow и onboarding --- готовы, untracked) + TaskBook +
Buddy + Popover-презентер + Bridge-роутер (логика сессии --- готовы, untracked;
Suite 241/241) + PopoverForm/VCL-shell (gui + buildgui.cmd --- готовы, untracked;
bin\FreefallGUI.exe собран).

## Сквозные/мелкие хвосты

- `send_text` (input.text.append): ЗАКРЫТО (SendText + тест).
- Wiring capture в harness `loop`: ЗАКРЫТО. Осталась только ручная live-проверка Private-пути.
- Schema держим в lockstep с `protocol/freefall-protocol.v1.json` (additionalProperties:false).
- `client.state`: ЗАКРЫто решением (паритет = SendState + тесты).

## Команды

```
cmd /c "cd /d T:\GITHUB\freefall\delphi && powershell -ExecutionPolicy Bypass -File tools\fix-encoding.ps1 -Root T:\GITHUB\freefall\delphi"
cmd /c "cd /d T:\GITHUB\freefall\delphi && test.cmd"
cmd /c "cd /d T:\GITHUB\freefall\delphi && build.cmd && bin\FreefallConsole.exe demo"
cmd /c "cd /d T:\GITHUB\freefall\delphi && buildgui.cmd"
cmd /c "cd /d T:\GITHUB\freefall\delphi && bin\FreefallConsole.exe livecap 0"
```

Шелл здесь PowerShell: используй `$env:VAR`, `$LASTEXITCODE` (не `%VAR%`, не `&&`!).
`test.cmd` может вернуть 0 даже при падениях: ориентир --- строка «N tests, M failures»
в конце лога, а не код возврата.
Быстрая компиляция одного юнита: temp .dpr + `dcc64 -U"T:\GITHUB\freefall\delphi\src"`.

## Ключевые файлы

- `delphi/src/Freefall.UI.BrainProcess.pas` --- юнит (порт brain.rs), закоммичен (91409d7).
- `delphi/test/Test.BrainProcess.pas` --- фикстура 12 тестов, закоммичена (91409d7).
- `delphi/src/Freefall.UI.Confirm.pas`, `delphi/src/Freefall.UI.Onboarding.pas`,
  `delphi/src/Freefall.UI.TaskBook.pas`, `delphi/src/Freefall.UI.Buddy.pas`,
  `delphi/src/Freefall.UI.Popover.pas` + их фикстуры --- ЗАКОММИЧЕНЫ (8a1fd7f).
- `delphi\test\FreefallTests.dpr` --- HEAD (8a1fd7f) регистрирует 6 фикстур
  (brain/confirm/onboarding/taskbook/buddy/popover); правка work-дерева добавляет
  седьмую (bridge) --- unstaged, войдёт в bridge-коммите.
- `delphi/src/Freefall.UI.Bridge.pas`, `delphi/test/Test.Bridge.pas` --- пара
  untracked (роутер живой сессии -> TaskBook/Buddy/ask-очередь, +10 тестов), ждут
  bridge-коммита.
- `delphi/src/Freefall.UI.PopoverForm.pas`, `delphi/gui/FreefallGUI.dpr` --- ЗАКОММИЧЕНЫ
  (8a1fd7f): VCL-форма 360x362 + tray-иконка. Форма: шапка/точка статуса/status word из
  Popover.pas, brain-note strip, ask+Ask, 4 TSpeedButton ('.Down = активный, drive
  disabled без consent), Recent-строки из FFRecentCount (FFRecentLine); footer
  History(disabled)/Settings/Quit; CloseQuery прячет форму (кроме Quit); Quit ->
  Application.Terminate; позиционируется по Screen.WorkAreaRect; settings.ini через
  FFLoadSettingsFile/FFSaveSettingsFile (procedure, Err-проверка + MessageDlg).
- `delphi/buildgui.cmd` --- UNTRACKED (осиротел от рецепта GUI-shell, в 8a1fd7f не вошёл):
  собирает bin\FreefallGUI.exe. Решить: закоммитить отдельно или удалить.
- `delphi/src/Freefall.UI.Settings.pas`, `delphi/test/Test.Settings.pas` --- закоммичены
  вместе с 91409d7 (persist: поле `OnboardingStep` + ключ `onboarding_step`, +1 тест).
- `delphi/src/Freefall.UI.Settings.pas`, `delphi/src/Freefall.UI.Credentials.pas` --- закоммичены (300248f).
- `delphi/src/Freefall.Client.pas`, `Freefall.Privacy.pas`, `Freefall.Keys.pas`,
  `Freefall.Background.pas`, `Freefall.Backend.Win.Ax.pas`, `Freefall.Runner.pas`,
  `Freefall.Safety.pas`, `Freefall.Session.pas`, `Freefall.Backend.pas`+`Freefall.Backend.Fakes.pas`.
- `delphi/harness/FreefallConsole.dpr` --- CLI-харнесс (demo/conn/livedemo/loop/livecap/pwprobe/ax/win).
- Reference (read-only): `clients/core/src/session.rs`, `clients/windows/src/brain.rs`,
  `clients/windows/src/background.rs`, `clients/windows/src/keys.rs`,
  `protocol/freefall-protocol.v1.json`, `src/freefall/config.py` (key_envs),
  `app/Sources/FreefallApp/AppState.swift`, `app/Sources/FreefallCore/BrainLaunch.swift`.

## Подводные камни (выучено на этих шагах)

- Статический `Winapi.Windows.CreateProcess` AV-ится на этой машине. Spawn детей только через
  `GetProcAddress(GetModuleHandle('kernel32.dll'), 'CreateProcessW')` + типизированный funcref
  (проверено). ВАЖНО для stage-6 brain-process spawn.
- Winapi.Windows record-алиасы существуют (`_STARTUPINFOW`/`TStartupInfo`/`STARTUPINFOW`,
  `_PROCESS_INFORMATION`/`TProcessInformation`/`PROCESS_INFORMATION`), НО `^STARTUPINFOW`/
  `^PROCESS_INFORMATION` в параметре funcref НЕ компилируются (E2029 «Identifier expected
  but '^'»). Решило: в типе `TFFCreateProcessW` параметры `Pointer`, SI/PI объявлены как
  `STARTUPINFOW`/`PROCESS_INFORMATION`, в вызове `@SI`, `@PI`. Проверено компилируется.
- В Delphi 11.3 Win64 сравнение процедурной переменной с `nil` (`FConnectFn = nil`) НЕ
  компилируется (E2035 «Not enough actual parameters», интерпретирует как вызов). Нужно
  `if not Assigned(Func) then`.
- Кастануть через funcref по имени без `@` -> E2035; нужно `TFNThreadStartRoutine(@Proc)`.
- `TArray<string>` возвращать из функции можно через `SetLength(Result,N)` + индексная запись,
  но НЕ прямым присваиванием из динамического `array of string` (E2010) --- собирай по-элементно.
- Зарезервированное слово Delphi (контекст: `AS`) в имени параметра вложенной процедуры
  ломает компиляцию. Переименовать (`APair`).
- Комбинация signed/unsigned в арифметике -> W1024 (не блокирует, но лучше cast-ить:
  `Off + Integer(Read)`).
- Winsock: статические импорты (`external 'ws2_32.dll' name 'bind'` и т.п.) вместо
  GetProcAddress: хук ws2_32 возвращает ошибку 127 для всех экспортов. У Delphi синтаксис
  `external` НЕ содержит слова `library` (иначе E2029).
- `GetEnvironmentStringsW` на ЭТОЙ машине отдаёт degenerированный блок (только
  `ExitCode=00000000`, 38 байт), хотя `GetEnvironmentVariable` работает нормально.
  Юнит строит env-блок честно (parity с Rust Command), но потомок со своим env-блоком
  на этой машине получает почти пустое окружение => стенд-команды в тестах обязаны
  использовать АБСОЛЮТНЫЕ пути к exe.
- cmd.exe AutoRun (HKCU `Command Processor\AutoRun` -> conda hook) засоряет вывод юнит-
  спавнов и ломает PATH-резолв без флага `/D`; стенды в тестах всегда с `/D`.
- PowerShell не пропускает `>nul` в cmd без кавычек (ошибка на файл 'nul'): весь
  `cmd /c "..."` заворачивать в кавычки.
- Класс `Exception` объявлен в `System.SysUtils` (строка 380), НЕ в `System`: юнитам с
  try/except нужен `uses System.SysUtils` (в финальной Confirm-фикстуре не понадобился).
- `DUnitX.TestFramework` экспортирует собственные перегруженные `WriteLn` (L127-128):
  многоаргументный `Writeln(a, b, c)` внутри фикстуры невалиден (E2034/E2250). Диаг-печать
  в тестах --- только одно-аргументная конкатенация или её отсутствие.
- DUnitX сам подхватывает фикстуры через RTTI-плагин (`DUnitX.FixtureProviderPlugin.pas`):
  правка `RegisterTestFixture` НЕ изолирует прогон (одна ручная регистрация дала 162 теста
  вместо 12; полный возврат регистраций дал 184). В бисекции доверять именам тестов в
  логе, а не счётчику registrations.
- На этой машине FP-сравнение с NaN/Inf поднимает EInvalidOp --- даже когда NaN/Inf
  построены через `Move` из бит-паттерна (без делений). Поэтому `FFIsFinite` в Confirm ---
  целочисленная маска экспоненты `(Bits shr 52) and $7FF <> $7FF`, а внутри --- вложенные
  `if` вместо жадного `and` (Delphi не short-circuit'ит `and`: оба операнда вычисляются).
  NaN/Inf в тестах строить бит-паттернами, никогда `0/0` или `1/0`.
- `System` НЕЛЬЗЯ перечислять явно в `uses` (E2004 «Identifier redeclared: 'System'»).
  `IntToStr` в Delphi 11.3 лежит в `System.SysUtils` (не в «бесплатном» System) --- юниту
  нужен явный `uses System.SysUtils`, иначе «Undeclared identifier».
- Объявления функций уровня юнита НЕЛЬЗЯ вкладывать в `type`-блок: после первого
  объявления типа `function Foo(...)` внутри той же секции сбивает парсер (E2070
  «Unknown directive», каскад E2029, затем baoE2065 «Unsatisfied forward declaration»).
  Функции - ПОСЛЕ type-блока, прямо в interface (проверено на Freefall.UI.Buddy).
- `Label` --- запрещённое имя (зарезервированное LABEL): E2049 «Label declaration not
  allowed...», E2029 на обращениях. Поле MenuBarActivity названо `State` с пометкой,
  что в Swift это 'label'. Не использовать Label как идентификатор нигде.
- `Integer(Double)` / `Integer(Single)` --- E2089 «Invalid typecast»: явный каст
  real->integer запрещён компилятором. обход: `Integer(Trunc(x))` / `Integer(Round(x))`
  (Trunc/Round возвращают целочисленный тип; integer->integer кастится). Проверено
  на Freefall.UI.Popover.
- `EncodeTime(AHour, AMin, ASec, AMSec)` --- порядок аргументов часы->минуты->секунды->
  миллисекунды. «5 минут» = `EncodeTime(0, 5, 0, 0)`, а НЕ `(0, 0, 5, 0)` (перепутал -
  стоил один тест-цикл в Popover-фикстуре).
- Time-значения квантуются до целых миллисекунд (`Round(S * 1000) / 1000`) ПЕРЕД
  усечением: двоичная пыль TDateTime-арифметики иначе превращает 90.0 в 89.999... и
  Trunc даёт 89 instead of 90 (страховка в FFTaskSeconds/FFAgoText).
- VCL-факты (проверены на PopoverForm): у `TTrayIcon` есть Icon/PopupMenu/OnClick/Visible
  (Vcl.ExtCtrls); `Screen` объявлен в `Vcl.Forms` (WorkAreaRect --- позиция окна).
  `TIcon.Create()` БЕЗ аргументов (Handle проставляешь сам, `TIcon.Create(Self)` --- E2034).
  У `TForm` НЕТ свойства ShowInTaskbar (только Application.MainFormOnTaskBar := False +
  ShowMainForm := False + CreateForm); OnClick-хендлеры обязательно `(Sender: TObject)`.
  `MessageDlg(Msg, DlgType, Buttons, HelpCtx): Integer` --- 4 параметра, без ЗАголовка
  (инлайн; чтобы не было hint H2443 --- добавь `System.UITypes` в uses, иначе inline не
  расширяется). `TControl.Color` закрыт (protected, E2362) --- перекрашивать кнопки нельзя;
  для сегментного switcher использовать `TSpeedButton.Down` + Font.Style.
  `FFSaveSettingsFile` --- PROCEDURE (не функция!): проверять `Err <> ''`, не «if not».
  Выход из App: `Application.Terminate` после Close, иначе Application.Run крутится вечно.
  `clOrangeRed` не существует (есть clYellow/clOrange) --- для статуса использовать clRed.

## Жёсткие правила (из AGENTS.md)

- Тесты headless на фейках (`Freefall.Backend.Fakes.pas`); не трогать Win32 в core-логике
  (Session/Plan/Runner/Client --- только через интерфейсы бэкендов).
- После любой правки в `src\`: `tools\fix-encoding.ps1` + байт-проверка
  (`.pas/.dpr/.sql/.md` = UTF-8 BOM + CRLF; `.cmd/.ps1/.psm1/.inc` = ASCII без BOM + CRLF).
- Смоук: `test.cmd` -> `build.cmd` -> `bin\FreefallConsole.exe demo` (без «validation rejected»).
- Имена тест-методов не должны конфликтовать с символами юнитов Freefall.
- Пользователь коммитит сам; ассистент готовит message + staging. CONTINUE.md НЕ коммитить.
- Языки: пользователь говорит по-русски, ассистент отвечает по-русски.
- `delphi/AGENTS.md`: работа только внутри `delphi\`; не трогать `protocol/`, `clients/`,
  Python-деревья --- reference/source of truth.