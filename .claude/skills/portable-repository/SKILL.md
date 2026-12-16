---
name: portable-repository
description: Keep this repository free of anything specific to one development setup. Use before every commit, and when writing docs, comments, test data, skills or AGENTS.md notes that touch paths, devices, displays, other projects or machine measurements.
---

# Write what holds on any clone

Someone who clones the repository has none of your folders, devices, accounts or other projects. Everything committed (code, comments, docs, test data, skills, commit messages) has to make sense to them.

| Instead of | Write |
|---|---|
| A path of your disk (`<drive>:\...`, `/home/<you>/...`) | The environment variable or option that names it, or a made up one (`C:\repo\...`, `/home/me/work`) |
| The name of your display, audio device, computer or phone | The file or variable that holds it (`demo_kit/test_settings.txt`, `DEMO_MONITOR`), a made up name in tests |
| "I have not installed ...", "on my computer it is in ..." | What a tool needs and how to say where it is |
| A project or file next to this repository, a link or junction into it | Nothing, or what the reader needs of it written here. A public repository may be linked by its address |
| Your own copy of a dependency | Where to get it (address, branch) and the folder this repository expects it in |
| "my project", status of your own work elsewhere | The fact about this library |

Fine as they are: the licence's name, addresses of public repositories, standard install paths a program searches (`C:/Program Files/...`), and the processor a benchmark number was measured on (the number means nothing without it).

Facts about your own setup that you want to keep go in files outside the repository or in git ignored ones.

## Check before a commit

`odin run tool/test` (and so the push hook) fails on an added line that says your home folder, your user or computer name, where the clone is, a project folder next to it or the display of `demo_kit/test_settings.txt`. A line that has to say one of them ends with the comment `local-ok`. The names are read from the machine the check runs on, none of them are stored here.

It cannot tell the rest: other devices, accounts, remarks like "here it is installed in ...". Read the added lines for those, and the commit message.
