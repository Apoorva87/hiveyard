#!/bin/bash
# Prepare the two folders the agents work in. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")/../.."
. checks/output.sh

lab="$PWD/.local/handoff"
mkdir -p "$lab/planning"
if [ ! -e "$lab/builder" ]; then
    git worktree add --detach "$lab/builder" HEAD >/dev/null 2>&1
    report pass lab 'Created the builder worktree'
else
    report pass lab 'The builder worktree already exists'
fi
report step lab "Coordinator planning folder: $lab/planning"
report step lab "Builder worktree:            $lab/builder"
report step lab 'Select these two folders when you create the agents in Buzz.'
