---
name: portable-repository
description: Keep this repository free of anything specific to one development setup. Use before every commit, and when writing docs, comments, test data, skills or AGENTS.md notes that touch paths, devices, displays, other projects or machine measurements.
---

# Write what holds on any clone

Someone who clones the repository has none of your folders, devices, accounts or other projects. Everything committed (code, comments, docs, test data, skills, commit messages) has to make sense to them.

| Instead of | Write |
|---|---|
| A path of your disk (`<drive>:\...`, `/home/<you>/...`) | The environment variable or option that names it, or a made up one (`C:\repo\...`, `/home/me/work`) |
| The name of your display, audio device, computer or phone | The file or variable that holds it (`demo_kit/monitor.txt`, `DEMO_MONITOR`), a made up name in tests |
| "I have not installed ...", "on my computer it is in ..." | What a tool needs and how to say where it is |
| A project or file next to this repository, a link or junction into it | Nothing, or what the reader needs of it written here. A public repository may be linked by its address |
| Your own copy of a dependency | Where to get it (address, branch) and the folder this repository expects it in |
| "my project", status of your own work elsewhere | The fact about this library |

Fine as they are: the licence's name, addresses of public repositories, standard install paths a program searches (`C:/Program Files/...`), and the processor a benchmark number was measured on (the number means nothing without it).

Facts about your own setup that you want to keep go in files outside the repository or in git ignored ones.

## Check before a commit

Stage the change, then look at what the added lines say. In Git Bash or sh, from the repository:

```sh
git diff --cached -U0 | grep '^+' | grep -v 'github\.com' |
  grep -n -i -E "[a-z]:(\\\\|/)+(users|projects)|/(mnt/)?c/users/|this (pc|machine)|${USERNAME:-$USER}|$(hostname)"
```

No output is the aim. A hit that is a sentence about the reader's own machine is fine. The command cannot know your display, device or sibling project names: read the added lines for those.
