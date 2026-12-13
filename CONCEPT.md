# Robot — teach it once, it repeats it

A general-purpose desktop application for repetitive UI tasks.
You demonstrate a task once; the robot learns the steps and repeats
them on demand, with new data each time.

It is not a macro recorder. Macros replay mouse coordinates and break
when anything moves. Robot replays *intent*: "click the Publish
button", "type the title here", "wait until this dialog appears".

## The loop

1. **Teach** — Press Record, do the task normally in any app.
   Robot captures clicks, typing, scrolling, key presses, the active
   app/window, and a screenshot crop of every element you touched.
2. **Review** — The recording becomes an editable step list:
   "Click 'New chapter'", "Type {{title}}", "Press Cmd+S".
   Delete mistakes, reorder steps, add waits.
3. **Generalize** — Mark changing values as variables ({{title}},
   {{price}}, {{email}}). Wrap steps in a loop to run them once per
   row of a list or spreadsheet. Add conditions: "only if this
   dialog appears", "repeat until this button disappears".
4. **Run** — Pick a routine, fill in the variables (or import a
   list), and watch it work. A dry-run mode highlights each target
   without clicking, so you can verify before trusting it.
5. **Approve** — Steps you flag as risky (Publish, Send, Delete,
   Pay) pause the run and wait for your confirmation.
6. **Repair** — If an element can't be found, the robot stops and
   asks you to point at it. It updates that step's anchors, so the
   same failure doesn't happen twice.

## How it finds elements (anchors, tried in order)

1. **Accessibility tree** — the element's role and label from the OS
   ("button, Publish"). Most reliable; survives layout changes.
2. **Text on screen (OCR)** — find the visible words near where the
   element was.
3. **Image template** — match the screenshot crop captured while
   teaching (the technique the original robot01.py used).
4. **Relative position** — coordinates relative to the window, as a
   last resort.

Each step stores all available anchors plus the app and window title,
so replay can verify it is in the right place before acting.

## Step model

A routine is a plain, human-readable file (JSON/YAML), so routines
can be versioned in git and shared:

```yaml
name: Publish chapter
variables: [title, body]
steps:
  - click: { label: "New chapter", app: "Browser" }
  - type: "{{title}}"
  - key: Tab
  - type: "{{body}}"
  - click: { label: "Publish" }
    approval: required
```

Step types: click, double-click, right-click, type, key, scroll,
drag, wait-for (element/text/time), loop, if, approval gate.

## Safety rules

- Global stop hotkey and mouse-corner failsafe, always active.
- Never types passwords; credential fields pause for the user.
- Approval gates on irreversible actions, on by default when a
  button label matches words like publish/send/delete/pay.
- Full run log with a screenshot per step, so failures are auditable.
- Routines run locally; screenshots and data stay on the machine.

## Stack (decided 2026-12-13)

Swift + SwiftUI, native macOS. Recording via CGEventTap, element
labels via the Accessibility API, screenshots via ScreenCaptureKit,
OCR via Vision, replay via CGEvent. Core logic (routine model,
variables, approval gates, anchor fallback, planner) lives in a
platform-neutral RobotCore package; scaffold at `RobotApp/`.

## MVP (v0.1)

- macOS first.
- Record clicks + typing in a single app window.
- Step list editor: rename, delete, reorder, set variables.
- Replay with accessibility + image anchors.
- Dry-run highlighting and approval gates.
- One example routine shipped, recorded live in the demo.

## Later

- Loops over spreadsheet/CSV rows.
- Conditions and wait-for-element steps.
- Windows support.
- Routine library: export/import routine files.
- Optional AI assist: describe a step in words ("click the blue
  save button") and let vision find it when anchors fail.

## Why it wins

Existing tools force a choice: fragile coordinate macros, or
programmer-only RPA suites. Robot is for everyone who repeats the
same clicks every day: demonstrate once, review in plain language,
and let it repeat — asking for help instead of guessing when the
screen changes.
