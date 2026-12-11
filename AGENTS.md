# Fork Rules (`lutfi238/baocode`)

## Upstream Sync & Release Policy

- When updating from `upstream` (`baocode-dev/baocode`), merge only up to the latest **released** upstream tag (e.g., `v2.0.13`), not unreleased commits on `upstream/main`, unless explicitly requested by the user.

## Non-ACP Main Chat (e.g., GPT / `bao_agent`) Calling Antigravity Subagents

- Before modifying or resolving conflicts around Antigravity subagent dispatch from `bao_agent` (`DartCoreTransport`), check whether `upstream` has implemented its own support/fix for non-ACP main chats (such as GPT/OpenAI/custom providers) invoking Antigravity (`ProviderProtocol.agy`) subagents via ACP.
- **If upstream does not have it yet:** keep and use this fork's custom implementation (`AgySubagentDispatch` in `lib/kernel/antigravity/agy_subagent_io.dart`, wired in `lib/kernel/claude_code/dart_core_transport_io.dart` and `SubagentDispatch` / `AgentLoop.runSubagentTurn` in `packages/bao_agent`).
- **Once upstream provides an official implementation:** remove/replace our custom implementation and adopt upstream's implementation instead.

## Fork Updater Policy (`notifyOnly`)

- Keep `UpdateService(..., notifyOnly: true)` in `lib/main.dart` (`_startUpdates`) so release builds still check `dl.baocode.dev/releases/latest.json` and notify the user when upstream releases a new version, **without** ever downloading or installing official binaries over this fork build.

## General

- Reply to the user using their current natural language.
- After changing code, run only the tests related to the change; the full test suite is slow.
