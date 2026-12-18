# factorio-splitscreen: rules for Gemini (and Claude)

Your global rules (`gemini-workflow.md`: own copy, `gemini/*` branches, never merge or deploy, Gitea labels,
handoffs) apply here as well. This file only adds what is special about factorio-splitscreen, and wins where they differ.

- Your copy: `<projects folder>\factorio-splitscreen\.worktrees\factorio-splitscreen-Gemini`. Before each job:
  `git fetch`, then branch `gemini/<short-name>` from the latest `origin/main`.
- Gitea: https://<private Gitea>/dr2k/factorio-splitscreen. Your work is the issues labelled `agent:gemini`.
- Pull requests: label `needs-review`, `Fixes #<issue>`. Claude reviews and merges.
- Every issue is also the user's: assign `dr2k` to every issue you open (keep the `agent:*` label for who does the
  work), and assign `dr2k` to any open issue that has no assignee.
- Design and open questions: `docs/DESIGN.md`. Update it when an issue answers one of its questions.
- Never touch the user's real Factorio install, saves or settings. Test with `--config` pointing at a folder inside
  this repo (git-ignored), like the activist mod's `.testenv/`.
- The mod targets Factorio 2.x, base game. Launcher scripts must run on SteamOS (bash, no extra packages beyond what
  PartyDeck needs).
