---
name: preflight
description: Verify checkout paths, local tools and patch context before using a handoff.
---

- Resolve the worktree with `git rev-parse --show-toplevel`. Search from there with `rg --files` including hidden paths when needed. Quote paths and use fixed-string search for literal code.
- Inspect the installed command's usage or local script before using old options. Check available dependency-free modes when packages are absent.
- Read the current target before preparing a patch. Match the smallest unique context.
- Pass the handle documented by the wait tool. A missing task does not confirm completion.
