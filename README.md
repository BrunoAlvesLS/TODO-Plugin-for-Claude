# To-Do List with Azure DevOps Sync (`todo-pane`)

A to-do list that opens beside your Claude chat (`/todo`). Add, edit, tick off, remove and drag to reorder tasks, and press ▶ Start to drop a ready-made opening prompt for a task into the chat box. Optionally it keeps itself up to date from Azure DevOps (read-only, Windows): your assigned tickets, mentions, PR replies, review requests, failing builds and merge conflicts become tasks, with a notification.

![The TODO pane in the Claude desktop app, with people's names blurred](docs/todo-pane.png)

*Names are blurred. Orange "New" marks recent tasks, yellow "in progress" tasks you started with ▶ Start, green "resolved" tasks that are done.*

The pane opens when you run `/todo`. In a brand new session, before your first message, the menu lists it as `/todo-pane:todo`; after the first message plain `/todo` works too. Both do the same.

When the automatic once-a-minute sync adds new tasks (a new item, or a closed one reopened by new activity), a Windows notification headed "Claude" appears ("New on your list", the first task, "(+N more)"), plus the same line in the session for 10 seconds; nothing during `quietHours` in alerts.json. Only the session whose save added the tasks alerts, once per sync. The first sync after a session starts, ↻ refresh, setup and settings changes do not alert. Each sync tick writes `heartbeat.txt` (epoch ms) to the data folder; while it is under 150 seconds old the scheduled job skips its own new-item notification (its sign-in notification is unchanged), so you get one alert, not two.

> **Agents: to add, change, tick off or remove tasks, edit `%USERPROFILE%\.claude\todo-pane\tasks.json` and nothing else.** The pane refreshes by itself. Read "Editing the list from outside" below first; the bundled skill `update-todo` (in `skills/`) is the short version. Needs plugin version 0.3.0 or newer. If `tasks.json` does not exist, do not create it (see below).

Windows only for Auto-sync (they use Windows Task Scheduler and Windows notifications). The list itself works anywhere.

## Setup

### From your organization's plugin library

If your organization has published this plugin: open the Claude app, go to **Settings → Plugins**, find **todo-pane** and install it. Start a **new session** and run `/todo`. Updates arrive when the organization republishes the plugin; start a new session to use the new version. You need [Node.js](https://nodejs.org) on your PATH: the plugin runs `node` on every prompt (title hook) and for its file watcher. The skills named in `rules/generic.md` (`lsc-dev-toolkit:*`) are optional; without them Claude follows the written steps.

### For humans (2 minutes)

You need the Claude desktop app and [Node.js](https://nodejs.org) (required, on your PATH: the plugin runs `node` on every prompt and for its file watcher). For the Azure DevOps Auto-sync you also need Windows and the [Azure CLI](https://aka.ms/installazurecliwindows) signed in with `az login`.

1. On the GitHub page of this repo press **Code → Download ZIP**.
2. In the Claude app open **Settings → Plugins → Add** and import the ZIP file.
3. Start a **new session** and run `/todo`. The pane opens.
4. Optional: press **Set up** in the pane to turn on the Azure DevOps Auto-sync (see "Auto-sync" below).

Updating: download the new ZIP and import it again, then start a new session. Sessions that were already open keep the old version until you close them.

If the import is refused, the ZIP must have the `.claude-plugin` folder at its top level. GitHub's ZIP puts everything inside one extra folder; unzip it and zip the inside of that folder instead. Or use the manual route in the agent steps below.

### For AI agents (set this up on the user's machine)

Do these steps in order and check each one. Never overwrite a file or setting the user already has; merge into it. Do not touch `%USERPROFILE%\.claude\todo-pane\` (the user's data: `tasks.json`, `alerts.json`, ...).

1. **Check prerequisites.** `node --version` must work (the plugin starts `node` for its file watcher and prompt-title hook). `az --version` is needed only if the user wants Auto-sync. The plugin loads only in the Claude desktop app (it is a pane plugin); it does nothing in a plain terminal session. If a prerequisite is missing, tell the user and stop; do not install software without asking.
2. **Get the files.** If the user has no local copy, clone this repository into a stable folder of their choice (ask, or propose `%USERPROFILE%\claude-plugins\todo-pane`; not inside a temp or session folder). The folder you want is the one containing `.claude-plugin\plugin.json`. Check that `version` in that file is 0.3.0 or newer.
3. **Register the folder.** Read `%USERPROFILE%\.claude\settings.json` (it may not exist, or may have no `env` block). Set `env.CLAUDE_CODE_PLUGIN_DIRS` to the plugin folder's absolute path, with `\\` escaped in JSON. If the variable already has a value, keep it and add the new path in the same format as the existing entries (ask the user if you cannot tell the separator). Keep every other key in the file unchanged and keep the file valid JSON. Show the user the change.
4. **Verify it loads, without opening a session of theirs.** Run a throwaway headless session and read its debug log:
   ```
   claude -p "reply ok" --max-turns 1 --debug --debug-file <log path>
   ```
   Then search the log for `todo-pane`. `hooks module todo-pane@inline loaded` means success. `did not load` followed by a reason means failure: report the reason to the user. The headless run uses the user's real data folder, so it must not create, edit or delete tasks.
5. **Tell the user what to do next:** close and reopen Claude, start a new session and run `/todo-pane:todo` (plain `/todo` works after the first message). The pane opens only on that command. You cannot open it for them. After the first run `%USERPROFILE%\.claude\todo-pane\tasks.json` exists and the agent rules in "Editing the list from outside" apply.
6. **Auto-sync (only if the user asks).** Do not run the setup for them: it creates a Windows Task Scheduler job and needs the user's `az login`. Point them to the **Set up** button in the pane and to "Auto-sync: how it works" below.

Troubleshooting: `/todo` and `/todo-pane:todo` are "not installed" or the pane does not open → the plugin did not load; repeat step 4 and read the reason in the log, and check that the path in `CLAUDE_CODE_PLUGIN_DIRS` points at the folder that contains `.claude-plugin`. Changes to the plugin files take effect only in new sessions.

## Auto-sync: how it works

On first open the pane offers to set up Auto-sync. Setup does this, after you press Set up:

1. Writes `alerts.json` with default settings if it does not exist yet, and copies `scripts/ado-watch.ps1` to `%USERPROFILE%\.claude\todo-pane\ado-watch.ps1` (the plugin refreshes this copy at every session start while Auto-sync is on, and before every ↻ refresh).
2. Checks that your `az login` works (the script signs in with your own Azure CLI session, nothing is stored).
3. Creates a per-user scheduled job named `TodoPaneAdoWatch` that runs every `intervalMinutes` (5 by default). The job is imported from an XML definition (`hooks/core/job.ts`) so it also runs on battery power and runs a missed run after sleep or shutdown; plain `schtasks /Create` flags would block it on battery.
4. Runs once to take a baseline (existing items do not flood the list) and sends a test notification.

Requirements: the [Azure CLI](https://aka.ms/installazurecliwindows) installed and signed in with `az login` using an account that can see your organization's projects. If `az` is missing or signed out, setup stops with a message saying which. Once running, if the sign-in expires, Auto-sync pauses, one "TODO alerts paused" notification appears (at most every 12 hours) and it resumes by itself after `az login`. If `az` is not on your PATH, add `"az": "C:\\path\\to\\az.cmd"` to `alerts.json`.

The job is read only: it never writes to Azure DevOps. It writes `inbox.json` next to the settings file; the pane reads it every minute and turns each item into a task with a link to its source.

If there are no settings yet, setup looks for your organization (the git remote of the open folder first, then your Azure DevOps account) and offers it as a button; you can also type the organization name. No project is needed: tickets, mentions and PRs are read across the whole organization, so work in any project shows up. To watch only some projects, add a `projects` list to `alerts.json` later (see below). The ↻ refresh button next to the pane title runs the check right now. Tasks that came from Azure DevOps get an "↗ Open" button that opens the source (ticket, or the PR for build failures) in your browser.

### Several organizations

`organization` in `alerts.json` is the primary organization. To watch more, add an `organizations` list by hand (a setup screen for it comes later; the Settings tab keeps keys it does not manage):

```json
{ "organization": "contoso", "organizations": ["fabrikam", "northwind"] }
```

- The primary organization comes first, then the listed ones; names are trimmed, duplicates (any letter case) and blanks are skipped.
- There is one set of settings for all of them: every Settings-tab value (interval, look back, alert switches, ignored types, done states, tester state and field, roles, ignored numbers, quiet hours, projects, repository filter, parent states for the child check) applies to every organization alike. The `organizations` list is the only per-organization input. The project and repository filters are the same lists in each organization; an organization that has none of the listed projects is skipped for that run with a line in `watch.log`, and its tasks stay as they were.
- Task keys of the primary organization are unchanged (`wi-assigned:12345`). Other organizations get the organization, in lower case, before the number: `wi-assigned:fabrikam:12345`, `pr-review:fabrikam:678`. Their task titles start with `[fabrikam] `.
- Each organization is read on its own with the one `az login`. If one fails (sign-in, network, a web page instead of data), the others still update; the failed organization's tasks are kept as they were and nothing of it closes or alerts. A failure in the primary organization still marks the run incomplete, so nothing closes, as before.
- A newly added organization starts with a baseline: what is already open there is not turned into tasks or alerts, only what appears afterwards.

## In the list

- An orange **New** tag marks an open task created in the last 12 hours (Show "New" tag setting). It disappears when the task is started (in progress), done, or older than that. Tasks created before this feature existed have no creation time and never get it.
- The ▾ next to the status label sets it by hand: **New** (restarts the New tag), **To do** (clears in progress, done and the New tag), **In progress** (keeps the first start time), **Done**.
- ▶ **Start** writes the opening prompt for the task into the prompt box (see Playbook). The task becomes "in progress" and the session is named after it once you submit your next prompt. ↩ **Resume** (shown for in-progress tasks) goes back to the session it was started in.
- ✎ edits the text, ✕ removes the task (asks first), the box on the left ticks it done or reopens it, the ⠇ grip drags it to a new position. Done tasks show "resolved".

What gets added, and when it closes by itself:

| Event | Task closes when |
|---|---|
| A work item is assigned to you | it is closed, resolved or reassigned |
| With `roles` set: you hold any listed role on a work item (for example Assigned To or Developer) and its State passes that role's rule. Listed as the same "assigned" task | no role of yours passes any more. A ticket reassigned to someone else stays listed while you are still one of its listed roles and its State is not done for that role; a ticket in a state hidden for all your roles (say Reviewing) is hidden |
| New bug/task under a ticket assigned to you | it is closed |
| You are mentioned in a work item comment (your own comment that names you counts too, as a reminder to yourself) | you reply after the mention |
| Someone replied on your PR threads | no thread is waiting on your reply |
| Your PR has a failing build (status check or build validation policy) | the build is green again |
| You are the Tester (`testerField`, default `Custom.Tester`) of a ticket whose State is `testerState` (default Resolved, meaning ready to test) | the ticket leaves Resolved, or you are no longer the tester. Skipped when the ticket is already listed as assigned to you, or through a role (the assigned task covers it) |
| You are a reviewer and have not voted | you vote, or the PR closes. Once you have commented, it is dropped until the author pushes again **and** none of your threads is still waiting for an answer (a thread counts as answered when it is resolved or someone replied after you). A new push reopens the task even if you closed it by hand |

Removing (✕) an Auto-sync task makes it stay gone until its source has new activity; ticking it done keeps it in the list. One task per source: more activity on the same PR updates its task, it does not add another. A task you tick yourself stays closed until the source has new activity (for review tasks: a new push after your comments, once they are answered). Tasks closed by the watcher reopen if the source shows up again, and disappear 3 days after closing (change with `keepResolvedDays`); tasks you tick yourself expire by the same rule, and an expired alert task stays gone until its source has new activity.

## Where to change things

Everything personal lives outside the plugin, so plugin updates never overwrite it:

- Plugin Settings tab (Settings → Plugins → To-Do List → Settings) - the only place settings are edited; in the desktop app the pane's ⚙ Settings button opens it. Every field is optional. Fields with a default show it pre-filled, so what is in effect is visible; the filters (repository, projects, quiet hours, ignored numbers, roles) start empty. Fields:
  - **Sync every (minutes)**: 1 to 1439, default 5. The plugin recreates the scheduled job when the value differs from the job's, and checks it at every session start.
  - **Look back (days)**: default 30. **Keep resolved tasks (days)**: how long tasks closed by the watcher stay listed as "resolved", default 1, 0 removes them at the next sync. **Show "New" tag (hours)**: default 12, 0 turns the tag off.
  - **Restrict to repository(s)**: optional filter. Empty, the default, watches PRs in every repository; otherwise a comma-separated list of repository names, or `Project/Repository` to tell same-named repositories apart.
  - **Projects**: optional filter, comma-separated, for example `LSCentral, Update Service`. Empty or `all` watches the whole organization. Names that do not exist are ignored and logged in `watch.log`; if none exist the run does nothing (with several organizations: that organization is skipped for the run, see "Several organizations"). Items outside the list close by themselves like any resolved item.
  - **Alert switches**: one per alert type (assigned, PR replies, review requests, failing builds, merge conflicts, @mentions, new child items, ready to test), all on by default.
  - **Quiet hours**: like `22:00-07:00`: no notification, the list still updates. Empty means none.
  - **Ignored work item types**: never listed or alerted on, as the parent or the child; default `Epic, Feature`, `none` lists every type. **Ignored ticket / PR numbers**: never alerted on.
  - **Done states**: states that count as finished, default `Closed, Done, Removed, Resolved, Completed`. **Ready-to-test state** (default `Resolved`) and **Tester field** (default `Custom.Tester`).
  - **Parent states that stop the child check**: default `Closed, Done, Removed, Completed`. A new bug or task under one of your tickets is listed unless the parent is in one of these states, so children of a Resolved (ready-to-test) ticket count. Empty puts the default back (the done states minus the ready-to-test state).
  - **Ticket fields that make a ticket mine** and **Extra done states for those fields**: optional. List identity fields, for example `System.AssignedTo, Custom.Developer`, and a ticket where you are in any of them is listed for the assigned task and for new children under your tickets; the extra states (for example `Reviewing`) hide it on top of the done states. Empty means Assigned To only. When you list fields, include `System.AssignedTo` or assigned-only tickets disappear. A field that does not exist or is not an identity field is skipped and logged in `watch.log`. Being a reviewer is not a role: PRs where you are a reviewer already get their own `pr-review` task.
  - A change is applied at the next session start or option change, and the check runs at once.
  - On upgrade, blank Settings fields are filled with their defaults once (per plugin version, by `scripts/fill-settings-defaults.ps1`, which backs up `settings.json` to `settings.json.bak` first). Filled-in values are never changed. The filled values show from the next session.
- `%USERPROFILE%\.claude\todo-pane\alerts.json` - generated from the Settings tab because the scheduled job reads a file; do not edit it, edits to settings the tab manages are overwritten. It also holds the `organization`, which setup fills in, and the optional `organizations` list, which you add by hand (see "Several organizations").
- `%USERPROFILE%\.claude\todo-pane\watch.log` - what the last runs did.
- Task Scheduler, job `TodoPaneAdoWatch` - or use the pane's ⏻ Turn off button.
- Skill `update-todo` (in `skills/`) - ships with the plugin; teaches Claude to edit `tasks.json` for you ("mark ticket 12345 done in my todo"). Nothing to configure.
- Plugin option `playbookPath` - optional markdown file with your own wording for the opening prompts. See `rules/playbook.example.md`.

Other files in the same folder, written by the plugin and the job (no need to edit them):

- `inbox.json` - the job's current list of items; the pane turns it into tasks every minute.
- `tasks.json` - **the task list itself**, the source of truth. See "Editing the list from outside" below.
- `tasks-backup.json` and the plugin store (`%USERPROFILE%\.claude\plugins\store\todo-pane_*.json`) - copies of the list, rewritten after every change. They are only read at session start when `tasks.json` is missing or invalid. Do not edit them.
- `tasks.rejected.json` - the text of the last `tasks.json` edit that could not be loaded (see below).
- `pending-title.json` - the title for the session started with ▶ Start; the plugin's `UserPromptSubmit` hook applies it once and deletes it.

## Editing the list from outside (for Claude, scripts, or by hand)

`%USERPROFILE%\.claude\todo-pane\tasks.json` is the task list. The pane shows exactly what is in this file. Every change made in the pane is written to it first, and an edit made to it from outside shows up in every open pane within about a second (at most a minute if the file watcher could not start). To change tasks, edit this file; nothing else is needed and the pane does not have to be open.

### Before you start

- **Where the file is:** `%USERPROFILE%\.claude\todo-pane\tasks.json` on the machine you are running on (PowerShell: `$env:USERPROFILE\.claude\todo-pane\tasks.json`; bash: `$USERPROFILE/.claude/todo-pane/tasks.json`). Every user has their own copy; never assume another person's path.
- **If the file does not exist, stop. Do not create it.** The plugin is not installed, is older than 0.3.0 (check `version` in `.claude-plugin/plugin.json`), or has not started a session since it was updated. Creating the file would replace the user's real list the next time the plugin loads. Tell the user to update the plugin and open a new session.
- **Local only:** editing the list never writes to Azure DevOps. Marking a ticket's task done does not close, comment on or change the ticket.

### How to edit it (rules for an agent)

1. Read the whole file, change what was asked, and write the whole file back (UTF-8, a JSON array). Read it right before writing: the pane, the Auto-sync job or another session may have changed it a moment ago.
2. Leave every other task exactly as it is, including its fields. Never reorder, rewrite or drop tasks you were not asked to touch.
3. Do not edit `inbox.json`, `tasks-backup.json` or the plugin store file. Only `tasks.json`.
4. After you save, the plugin may rewrite the file in its standard layout (it fills in missing ids and closing info). Read it again before the next edit.
5. Times are milliseconds since 1970 (`Date.now()`).

### Fields of a task

| Field | Meaning |
|---|---|
| `id` | Whole number, unique, never reused. Leave it out on a new task and the plugin assigns the next one. |
| `text` | Required. What the task says. |
| `isDone` | `true` or `false`. Required on existing tasks; a new task without it is open. |
| `inProgress`, `startedAt` | In progress: `inProgress: true` plus the start time. |
| `createdAt` | Creation time; drives the orange **New** tag for 12 hours by default. Filled in for new tasks. |
| `closedBy`, `closedAt` | Set when done: `"user"` for a task you or the user closed, `"auto"` when the Auto-sync job closed it. Filled in for you when you set `isDone: true`; removed when you reopen. |
| `key`, `rev`, `url` | Only on tasks Auto-sync added. Do not change them (see below). |
| `sessionId`, `appSessionId` | The session a task was started in (for Resume). Do not change. |

### Recipes

The first task in the array is shown first.

- **Add a task:** insert `{"text": "Review the release notes"}` at the start of the array. Nothing else is needed.
- **Mark done:** set `"isDone": true` (and remove `"inProgress"` or set it to `false`). `closedBy: "user"` and `closedAt` are filled in. A done task shows as "resolved" and is removed after `keepResolvedDays` (1 by default).
- **Reopen / To do:** `"isDone": false`, `"inProgress": false`, and delete `startedAt`.
- **In progress:** `"isDone": false`, `"inProgress": true`, `"startedAt": <now>` (keep an existing `startedAt`).
- **New:** `"isDone": false`, `"inProgress": false`, `"createdAt": <now>`, delete `startedAt`.
- **Edit the text:** change `text`.
- **Remove a task:** delete its object. For a task that has a `key`, the removal is remembered like the ✕ button, so it stays gone until its source has new activity. When the user only says a task is finished, mark it done instead of deleting it.
- **Reorder:** move the object within the array.

### Finding the right task

Tasks Auto-sync added have a `key` that starts with the kind of event and ends with the ticket or PR number: `wi-assigned:12345` (assigned to you), `wi-mention:12345` (you were mentioned), `wi-tester:12345` (you are the tester), `wi-child:…` (new child item), `pr-reply:67890` (replies on your PR), `pr-review:…` (you are a reviewer), `pr-build:…` (failing build). Tasks from an additional organization have the organization in lower case before the number, `wi-assigned:fabrikam:12345`, and a `[fabrikam] ` title prefix. The same ticket can have several tasks (assigned and mentioned, for example). Match on the number in `key` or `text`. If more than one fits and the user did not say which, ask, or change all of them only when they asked for the whole ticket.

Auto-sync tasks close and reopen by themselves when the source changes (see the table above). A task that was closed by hand stays closed until its source has new activity.

### If the file is not valid

The whole file is rejected, nothing is half-loaded: the pane keeps the list it had, shows a warning, and saves your text to `tasks.rejected.json`. The next change made in the pane writes a good `tasks.json` over the bad one. Reasons: not valid JSON (a half-written file counts), the top level is not an array, a task without `text`, an `id` that is not a positive whole number or is used twice, or an `isDone` that is not true or false. Fix the file and save again.

## Code layout and adding another source (for developers)

Azure DevOps is one *source*; the list itself knows nothing about it. A source is an external, read-only process (a script on a schedule) that writes an inbox file in the data folder. The pane only reads that file, never the source's API.

```
hooks/register.tsx             everything that needs the host `$`: file I/O, commands, ops, rendering,
                               and the Azure DevOps section (ado* functions: setup, turn off, check now)
hooks/core/tasks.ts            pure helpers for tasks.json
hooks/core/reconcile.ts        pure: turns a source's inbox into task changes (add, reopen, auto-close, prune)
hooks/integrations/ado.ts      the Azure DevOps source: file names, job name, which task keys it owns
hooks/integrations/index.ts    SOURCES, the list of sources the pane reads
scripts/ado-watch.ps1          the Azure DevOps watcher (read-only)
scripts/ado-watch.selfcheck.ps1  offline check of the watcher's multi-organization handling (mocked Azure DevOps, temp folder)
scripts/fill-settings-defaults.ps1  fills blank Settings-tab fields with their defaults, once per plugin version
```

The inbox file is `{ "complete": true, "items": [ { "key", "title", "url", "rev", "baseline?" } ] }`. `complete: true` means `items` is everything currently open, so a task of that source that is missing gets closed. To add a source:

1. Write the script that produces its inbox file (any language, read-only against the external system, runs on its own schedule).
2. Add a descriptor next to `integrations/ado.ts` and list it in `integrations/index.ts`. Give its tasks a key prefix of its own (for example `jira:PROJ-12`) and set `owns` to match it. Auto-close and clean-up only touch keys a source owns, so one source can never close another's tasks.
3. A key that no source owns is never closed automatically.

Not generalised yet, on purpose: the setup screen, the scheduled job and the `alerts` state are still Azure DevOps only. Generalise them when the second source shows what is actually shared. Code files import each other without a file extension (`from './core/tasks'`); only code that does not use `$` can live outside `register.tsx`.

## Playbook (opening prompts)

`rules/generic.md` is the built-in playbook: it classifies a task into a case (address review comments, tagged in a ticket, start a ticket, review a PR, failed build, backport, test a ticket, ...) and writes the prompt for it. Cases that have a matching dev-toolkit skill name it on a `Skill:` line, and Claude invokes that skill (and falls back to the written steps if it is not installed). Your own playbook (`playbookPath`) takes the place of the generic wording, so name your own skills there.

To test the script by hand: `powershell -File %USERPROFILE%\.claude\todo-pane\ado-watch.ps1 -DryRun` prints what it would add. `-TestToast` raises a test notification.

If you ask your own Claude to change Auto-sync, point it at the Settings tab fields in `.claude-plugin/plugin.json` (`alerts.json` is generated from them). Never edit `ado-watch.ps1` in the data folder: the plugin overwrites it from its own `scripts/` copy at session start. Change the plugin's copy instead. The script never writes to Azure DevOps; keep it that way.
