#!/bin/zsh
# Symlinks every skill in this repo into the global skill folders:
#   ~/.claude/skills                                         Claude Code CLI/desktop, and Cursor (reads it as "claude" skills)
#   ~/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/skills   Xcode's Claude agent
# Links point at this checkout, so `git pull` updates every agent. Safe to re-run.
set -euo pipefail
repo=${0:A:h:h}
targets=(
  "$HOME/.claude/skills"
  "$HOME/Library/Developer/Xcode/CodingAssistant/ClaudeAgentConfig/skills"
)
for target in $targets; do
  if [[ ! -d ${target:h} ]]; then
    echo "skip $target (agent not installed)"; continue
  fi
  mkdir -p $target
  for skill in $repo/skills/*(/); do
    link=$target/${skill:t}
    if [[ -e $link && ! -L $link ]]; then
      echo "skip $link (a real folder is there; remove it to link this repo's version)"
    else
      ln -sfn $skill $link
    fi
  done
  # Remove links into this repo whose skill was deleted or renamed.
  for link in $target/*(N@); do
    [[ $(readlink $link) == $repo/skills/* && ! -e $link ]] && rm $link && echo "removed stale ${link:t}"
  done
  echo "linked $(ls -d $repo/skills/*/ | wc -l | tr -d ' ') skills into $target"
done
