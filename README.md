<p align="center">
  <img src="Resources/AppIcon.svg" width="128" height="128" alt="The Mothership app icon">
</p>

<h1 align="center">The Mothership</h1>

A native macOS command center for your projects. Each project in the sidebar has its **agents** (Claude Code, Codex, …), **commands** (dev servers, queue workers, …) and **terminals**, all running in tmux, so they keep running when you quit or rebuild the app.

![A project's dev server running in The Mothership](screenshots/command.png)

## Installation

You need macOS 15 or later, on Apple Silicon or Intel. Nothing else: tmux comes inside the app.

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

Right-click a project's name to rename it, point it at a different folder, or remove it. Removing a project never touches its folder.

**Review changes:** click the **±** icon next to a project's name to slide a panel in from the right with everything in that folder that differs from the last commit: edited, new and deleted files, as a diff with line numbers. Click a file to fold it; right-click a file or a line to copy it. The panel refreshes while it is open, never changes the repository, and lies over the terminal without resizing it. Drag its left edge to change its width, and click the icon again to close it. It needs git (Apple's developer tools or Homebrew's).

![A terminal in The Mothership](screenshots/terminal.png)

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
    ./scripts/release.sh 0.2.0  # build the universal release zip with tmux bundled

To publish a release, push a version tag: `git tag v0.2.0 && git push origin v0.2.0`. GitHub Actions runs the tests, builds the zip and attaches it to a new GitHub Release. To check the build on GitHub without publishing, run the workflow by hand: **Actions › Release › Run workflow**.

The app icon is drawn in `Resources/AppIcon.svg`. After editing it, run `scripts/make-icon.sh` (needs `brew install librsvg`).
