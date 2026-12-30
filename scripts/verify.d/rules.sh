#!/usr/bin/env bash
# The commit hook sees only changed files; this checks every committed one.
.githooks/check-tree --tree HEAD
