# Smoke scenario: the app against its pinned engine

What AppProbe runs after the engine pin moves or a screen changes: the app starts the pinned engine, its screens
reach the engine and read back what it says. No build is started, so no coding agent runs and nothing is spent.

Every row launches the app with `--check`: the engine's settings, projects and inbox go to a fresh temporary folder,
so the person's own projects are neither listed nor changed.

Build the bundle first (`Tools/make-app.sh`), then run it from a Claude session (the `appprobe` MCP server's
`checklist` tool) or the shell:

```bash
appprobe checklist scenario=Docs/hand-test/SMOKE.scenario.md launch=$PWD/.build/CraftAnythingNative.app
appprobe checklist scenario=Docs/hand-test/SMOKE.scenario.md launch=$PWD/.build/CraftAnythingNative.app rows=3
```

The MCP tool reads `launch:` from the folder the run starts in (the repository's root); the command line reads it
from the scenario's folder, so it's given in full there. The development bundle has no engine
inside it, so the app finds `Engine/bin/craft-anything-cli` from there; pass `launch=` for a release bundle, which
carries its own.

```scenario
app: CraftAnythingNative
launch: .build/CraftAnythingNative.app
args: ["--check", "-ApplePersistenceIgnoreState", "YES"]
window: {"width": 1100, "height": 720}
fresh: true
```

## The engine

- [ ] The app starts the pinned engine, and the toolbar says which one.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine [0-9.]+ · [0-9a-f]{7} · [0-9]+ tools$" timeout=30000  # version, pinned commit and tool count
  expect find("id=mode").count == 1  # the Clean room / Deep switch is there
  shot "engine ready"
  ```

- [ ] A check keeps to a folder of its own: no project of the person's is listed, and a new one would be saved in the check's folder.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  expect find("id=sidebar.project").count == 0  # none of the person's projects
  expect find("role=statictext name=None yet").count == 1  # the list says so
  expect find("id=savedIn").0.name matches "CraftAnythingNative-check-"  # projects go to the check's folder
  ```

## New Build

- [ ] Start Building waits for a request, and a website original asks for its address.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  expect find("id=startBuilding enabled=false").count == 1  # nothing asked for yet
  act id=request action=set_value value="A one-page tip calculator"
  until find("id=startBuilding enabled=true").count == 1  # a request is enough with no original
  act role=radiobutton name="A website" exact=true action=press
  until find("id=address").count == 1  # the address field appears
  # Start Building is never pressed: that would start a coding agent.
  ```

## Tools

- [ ] A tool picked in Tools runs in the engine and its result is shown.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  act id=sidebar.tools action=press
  until find("id=findTool").count == 1
  act id=findTool action=set_value value=core_session_show
  until find("id=tool.core_session_show").count == 1  # the list is filtered to it
  act id=tool.core_session_show action=press
  until find("id=runTool").count == 1
  act id=runTool action=press
  until find("id=toolResult").count == 1 timeout=20000
  expect find("id=toolResult").0.name matches "\"clean_room\" : true"  # the engine's own answer: a new session is in Clean room
  ```

## Browser

- [ ] The browser takes an address, and Clone waits for a page on the web.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  act id=sidebar.browser action=press
  until find("id=browserAddress").count == 1
  expect find("id=cloneSite enabled=false").count == 1  # nothing open, nothing to clone
  act id=browserAddress action=set_value value="not an address" commit=return
  until find("id=browserError").count == 1  # it says so instead of searching
  # A website is never opened here: that needs the network, and Clone would start a coding agent.
  ```

## Clean room and Deep mode

- [ ] Deep mode asks first, and staying in Clean room leaves the switch where it was.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  act role=radiobutton name=Deep exact=true action=press
  until find("surface=app role=button name=Stay in Clean Room").count == 1  # the app asks before turning it on
  pause 600  # the alert's buttons take a press only once it has finished appearing
  act surface=app role=button name="Stay in Clean Room" action=press
  until find("surface=app role=button name=Stay in Clean Room").count == 0
  until find("id=checkmark.shield").0.value == "1" timeout=5000  # the toolbar's Clean Room half is still the chosen one
  ```

## Settings

- [ ] Settings › Game assets names who makes a game's pictures.
  ```steps
  until find("id=engineBadge").0.name matches "^Engine " timeout=30000
  menu "App › Settings…" press
  until find("surface=app role=popupbutton name=Pictures").count == 1
  expect find("surface=app role=popupbutton name=Pictures").0.value matches "Gaea"  # Gaea is the engine's default picture model
  shot "game assets settings"
  ```
