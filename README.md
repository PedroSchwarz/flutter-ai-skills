# flutter-ai-skills

Private Flutter/Dart skills for Claude Code, packaged as a plugin marketplace.

## Install (once, available in every project)

In Claude Code:

```
/plugin marketplace add PedroSchwarz/flutter-ai-skills
/plugin install flutter-skills@flutter-ai-skills
```

The repo is private, so this uses your local git credentials (SSH key or `gh auth login`).

## Skills

| Skill | Covers |
|---|---|
| `bloc-skill` | Bloc/Cubit with freezed sealed states and events, get_it `locator`, Page-owned blocs, child widgets with callbacks, go_router, events and concurrency, WebSockets, hydrated_bloc, testing |
| `rxdart-repository-skill` | `BehaviorSubject` + `ValueStream` in repositories for shared state (current user, settings) |
| `collection-skill` | `package:collection` vs Dart core: lookups, sorting, grouping, equality, data structures |
| `dio-networking-skill` | `ApiClient` over dio, typed `ApiException`, single-flight token refresh, retry, cancellation, uploads |
| `auth-session-skill` | Secure storage with reinstall wipe, `TokenStorage`, `AuthRepository`, `AuthBloc`/`LoginCubit`, logout cleanup |
| `flavors-config-skill` | Native flavors (Android, iOS, macOS) + `--dart-define-from-file` into a typed `AppConfig` |
| `drift-offline-first-skill` | drift database, `watch()` streams, offline-first sync, migrations with `make-migrations` |
| `observability-skill` | Sentry or Crashlytics, `package:logging`, `BlocObserver` without double reports, PII scrubbing |
| `theming-skill` | Material 3 themes, `ThemeExtension` tokens, dark mode, contrast |
| `performance-skill` | Profiling, rebuild scoping, lists, images, isolates, animations, perf tests |
| `accessibility-skill` | Semantics, tap targets, text scaling, announcements, guideline tests |
| `animation-skill` | Implicit vs explicit, AnimationController lifecycle, staggered/state-triggered/gesture-physics animations, go_router transitions, Hero, animation tests |
| `foundation-architecture-skill` | Staff-level foundations: pub workspaces, shared widget kit, service layer lifecycle, feature boundaries, lint policy, ADRs |
| `perf-dashboard-skill` | Measuring feed load, frames, startup, memory and battery; Sentry/Firebase reporting, in-app debug dashboard, CI perf budgets |
| `rendering-frame-budget-skill` | Deep jank work: timeline reading, Impeller costs, rebuild analysis, raster strategy, low-end vs flagship device tiers |
| `add-to-app-native-bridges-skill` | Add-to-app engines on iOS/Android, Pigeon, high-throughput channels, FFI and native assets, wrapping native SDKs |

Each skill works on its own and adapts to the project's stack. Where another skill goes deeper, it's mentioned as optional.

## Update

```
/plugin marketplace update flutter-ai-skills
```

Bump `version` in `.claude-plugin/plugin.json` when you change skills so installs pick up the new version.

## Adding a skill

Create `skills/<skill-name>/SKILL.md`:

```markdown
---
name: skill-name
description: What it does and when Claude should use it.
---

# Instructions
...
```

The frontmatter must start at column 0, and `name` should match the folder name.
