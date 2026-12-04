<p align="center">
  <img src="Resources/AppIcon.svg" width="128" height="128" alt="The Mothership app icon">
</p>

<h1 align="center">The Mothership</h1>

A native macOS command center for your projects. Each project in the sidebar has its **agents** (Claude Code, Codex, …), **commands** (dev servers, queue workers, …) and **terminals**, all running in tmux, so they keep running when you quit or rebuild the app. A changes panel shows what your agents have edited in each project, as a diff.

![A project's dev server running in The Mothership](screenshots/command.png)

## Installation

You need macOS 15 or later, on Apple Silicon or Intel. Nothing else to run it: tmux comes inside the app. The changes panel uses git, which you have if you installed Apple's developer tools or Homebrew's git.

1. Download `Mothership-<version>.zip` from the [latest release](https://github.com/digital-drifter/the-mothership/releases/latest) and unzip it.
2. Move **Mothership** to your Applications folder and open it.
3. The first time, macOS says it can't be opened, because the app isn't notarized by Apple. Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway**, then confirm. You only need to do this once.

You still install the agents you want to use (Claude Code, Codex, …) as usual.

### Building from source

You need the Xcode command line tools (Swift 6):

    xcode-select --install
    git clone https://github.com/digital-drifter/the-mothership.git
    cd the-mothership
    ./scripts/build-app.sh --with-tmux
    cp -R build/Mothership.app /Applications/

`--with-tmux` builds tmux from source and puts it inside the app. Without it the app uses tmux from Homebrew (`brew install tmux`).

## Usage

1. **Add a project:** click **Add Project** at the bottom of the sidebar (or press ⌘O) and choose the project's folder.
2. **Start an agent:** click **+** next to Agents, pick one and give it a name (it starts out as the agent's name, such as "Claude Code"). **Custom…** runs any one-off command under a name you choose.
3. **Add a command:** click **+** next to Commands and give it a name and a command such as `npm run dev`. It is added stopped: click the play button on its row to start it, and the stop button to stop it. Tick **Start automatically** to have it start whenever Mothership opens. Right-click a command for the same start and stop, plus restart, edit and delete.
4. **Open a terminal:** click **+** next to Terminals for a shell in the project folder.
5. **Choose your agents:** open **Settings** (⌘,) and tick the agents you use. Only those appear in the Agents **+** menu. Built in are Claude Code, Codex, Gemini CLI, Antigravity, GitHub Copilot, Cursor Agent, Aider, OpenCode and Amp; each needs its command-line tool installed (Antigravity's is `agy`).

Drag an agent, command or terminal up or down to reorder it within its group.

Each project's name has two icons to its right: **±** opens its changes, and the arrow folds or unfolds its rows. Right-click the name to rename the project, point it at a different folder, or remove it. Removing a project never touches its folder.

![A terminal in The Mothership](screenshots/terminal.png)

### Reviewing changes

Click the **±** icon next to a project's name. A panel slides in from the right with everything in that folder that differs from the last commit: edited, new and deleted files, as a diff with line numbers.

![The changes panel open over an agent](screenshots/changes.png)

- Click a file's row to fold or unfold it. Right-click a file to copy its path or its diff, and a line to copy that line.
- The panel refreshes every few seconds while it is open, so you can watch an agent work.
- It lies over the terminal without resizing it, and the keyboard stays with the terminal until you click in the panel. Drag the panel's left edge to change its width.
- Click the icon again, the panel's close button, or press Escape after clicking in the panel, to close it.

The panel only reads. It never stages, reverts or commits, and it does not run programs that a repository's own git config names. A submodule shows when the commit it points at changes, not for edits inside it. Very large files and binary files are listed without their contents.

### Tools

A tool is a saved set of written instructions that [Claude Code](https://claude.com/claude-code) carries out for you. Click **+** next to **Tools** at the top of the sidebar for a tool that belongs to the app as a whole, or next to a project's **Tools** for one that runs in that project's folder.

- **Instructions:** plain English, for example "Review the current branch against main and list what looks risky, with the command to run each relevant test." `{{input}}` is replaced by a line you type when you run the tool (tick **Ask me for a line of input first**), `{{last_run}}` by the time of the last successful run, and `{{now}}` by the current time.
- **When run:** a tool either works in the background and leaves a result, or opens a live Claude Code session in the sidebar that you can steer.
- **Results:** a background run leaves items in the tool's view, each with what it found, an optional drafted reply and any commands it proposes, all with **Copy** buttons. Dismiss an item when you've dealt with it. The count on the tool's row is what is still waiting.
- **What it may do:** a background run can always read inside its own folder (the project folder, or an empty folder of its own for an app-wide tool). Everything else has to be listed under **May use without asking**: reading elsewhere, changing files, the network, and every connector tool such as Slack. The **Add** menu has common sets, and after a run the tool's view lists each call that was refused with an **Allow** button, so you can run a tool once, allow what it needed, and run it again. Rules you have allowed for all of Claude Code in your own user settings apply too; a project's own Claude Code settings don't. **Must never use** is refused whatever else allows it.
- **Keep secrets out of reach:** because reading inside the folder is free, a project tool can read files such as `.env` there. Use an app-wide tool, which starts in an empty folder, for work that reads outside messages (Slack, email) and shouldn't see a project's files.
- **Running by itself:** a background tool can also start on its own, every so many minutes or at set times on the days you pick, while Mothership is open. A tool with an interval runs as soon as you save it, and again once the interval has passed since its last start. A set time missed by more than ten minutes (the app was closed, or the Mac asleep) is skipped. When such a run finds something new you get a notification; clicking it shows the tool. The tool's view shows when it runs next and what it has spent today, and **Pause** stops the schedule without stopping you running it by hand.
- **Cost:** each run shows what it cost. Pick the model per tool; Haiku is the cheapest, and you can set a spending limit per run.

Tools propose; they don't act. A tool is told never to change anything itself, and the commands it suggests are text for you to copy and run. Tools need Claude Code installed and signed in.

Quitting with ⌘Q leaves everything running; it is all there again the next time you open the app. Use ⌥⌘Q to stop everything and quit.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌘1 … ⌘9 | Select the first item of the Nth project and expand it |
| ⌘O | Add Project |
| ⌘, | Settings |
| ⌘Q | Quit, leaving every session running |
| ⌥⌘Q | Stop All and Quit: asks to confirm, then ends every session |

## Where things live

- Your projects and settings: `~/Library/Application Support/Mothership/projects.json`, managed by the app.
- Sessions run on a private tmux server, separate from your own tmux. To list them from a shell: `/Applications/Mothership.app/Contents/Helpers/tmux -L mothership ls` (or `tmux -L mothership ls` with Homebrew's tmux).

## Development

    swift test                  # run the tests
    ./scripts/build-app.sh      # build build/Mothership.app for this Mac
    ./scripts/release.sh 0.3.0  # build the universal release zip with tmux bundled

To publish a release, push a version tag: `git tag v0.3.0 && git push origin v0.3.0`. GitHub Actions runs the tests, builds the zip and attaches it to a new GitHub Release. To check the build on GitHub without publishing, run the workflow by hand: **Actions › Release › Run workflow**.

The app icon is drawn in `Resources/AppIcon.svg`. After editing it, run `scripts/make-icon.sh` (needs `brew install librsvg`).
