# flutter-ai-skills

Private Flutter/Dart skills for Claude Code, packaged as a plugin marketplace.

## Install (once, available in every project)

In Claude Code:

```
/plugin marketplace add PedroSchwarz/flutter-ai-skills
/plugin install flutter-skills@flutter-ai-skills
```

The repo is private, so this uses your local git credentials (SSH key or `gh auth login`).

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
