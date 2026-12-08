# Follow Agent and the desktop

Follow Agent shows an agent's real work as if someone were operating the
desktop beside you. Everything on screen comes from events the gateway
already records (transcripts, file watcher, command output, screenshots, web
tool calls). Presentation happens on the device: no extra prompts, no model
calls, no instructions appended to agent messages and no new gateway requests.

## Pipeline

```
gateway event ─▶ LiveActivityInterpreter ─▶ LiveActivityEngine ─▶ ActivityDirector ─▶ AgentDesktopTab
 (real record)     (LiveAction, never        (history, queue,       (scene, importance,     (windows, pointer,
                    invented)                 dwell, replay)          layout, caption)        apps)
```

* **Interpreter** (`Core/LiveActivityEngine.swift`): maps each event to a
  `LiveAction` with a surface and an origin: `Live` (streamed as it happened)
  or `Reconstructed` (redrawn from a recorded edit or command result).
* **Engine**: keeps 120 steps of history and a queue. Each step stays on
  screen for a dwell scaled by the director's importance. When more than six
  wait, runs of reading and housekeeping collapse to their last step; history
  keeps them all.
* **Director** (`Core/ActivityDirector.swift`, Foundation-only, tested on
  Linux and in XCTest):
  * *importance*: background (`ls`, `cat`), routine (reads, searches), notable
    (commands, web, opened images), key (edits, failures, test verdicts,
    generated visuals);
  * *scene* from the last eight steps: exploring, editing, debugging (a
    failure not yet followed by a pass), testing, building, git, browsing,
    visuals;
  * *focus hold*: a routine step can't replace the front app within 1.4 s;
  * *arrangement* on a settled scene change, at most every 6 s (2 s for key
    steps): code beside the terminal while debugging, testing or building; the
    browser large while browsing; photos beside code after edits; the chat
    keeps a narrow left column on wide screens; tall screens stack;
  * *chapters* for the timeline: a failure, its fixes and the passing rerun
    are one "Fixed a failure" chapter.
* **Desktop** (`Core/DesktopEnvironment.swift`): applies the cue. It never
  rearranges while a window is being dragged, after the user has moved,
  snapped, tiled or maximized a window (until Follow Agent is pressed again),
  in full screen or in the overview. Pinned windows float above the rest and
  are never moved or covered by the agent.

## Controls

| Control | Effect |
| --- | --- |
| Live | Following and up to date. Tap to pause following (⌃⌘P). |
| Catching up · n | Following, n steps waiting, played faster. Tap to jump to now. |
| Follow Agent · n | Following is paused (any manual interaction pauses it). Tap to resume and catch up (⌃⌘L). |
| Replaying | Recorded steps play back from history. Replay never reloads pages, reruns commands or dispatches live navigation. |
| Timeline (⌃⌘T) | Chapters and steps, each marked Live or Reconstructed. Tap a step to inspect it. Long-press for "Replay from Here". |
| Overview (⌃⌘O) | Every open window scaled into a grid. Tap one to bring it forward; Esc closes. |
| Pin (⌃⌘K) | Keep a window visible while following. |

Pausing Follow Agent never pauses the agent. Interrupting an agent is a separate command (⌘.).

## Windows

`WindowLayout` (pure geometry) covers clamping, magnets, edge and corner snap zones,
halves, thirds, quarters, tiling, director stages and the overview grid.
Windows open from and minimize into their dock icon. Drag and resize gestures
re-render only the moving window and write the model once at the end.

## Pointer

The agent pointer travels along a quadratic arc. Travel time follows Fitts's
law (about 0.1 s for a hop, at most 0.62 s across the screen). Motion uses
ease-in-out-cubic timing and is interpolated by SwiftUI on every frame (120 Hz
on ProMotion). A new travel starts from where the pointer is drawn. The pointer
is an arrow, a text caret over code and terminals, or a hand over web pages.
It clicks with a ripple only when it actually brings an app forward or
arranges windows. It is a viewing aid and never sends input to the machine.
