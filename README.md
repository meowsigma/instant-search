# Instant Search

A zero-daemon, instant file search overlay plugin for [Omarchy](https://omarchy.org/) (Quickshell + Hyprland).

Type or paste any filename or path and jump straight to it — **0% background CPU**, **0 extra RAM when closed**, and **brand-new files appear in under a second** without waiting for an indexer.

## How it works

Instead of running a heavyweight background indexer daemon or waiting for daily `updatedb` refreshes, Instant Search combines three lightweight lookups on demand:

1. **Direct path probe (~1 ms):** When you paste or type a path (including `~/`, `.config/...`, quoted paths, `file://` URIs, or terminal line-wrapped paths), it checks exact existence immediately and scopes live search to the deepest existing parent directory.
2. **Whole-PC index (`plocate`, ~8 ms):** Queries your system `plocate` index at idle priority (`nice -n 19 ionice -c 3`), filtering deleted entries (`-e`) and escaping glob metacharacters (`[`, `]`, `*`, `?`, `\`) so filenames search literally.
3. **Live home search (`fd`, ~60 ms warm):** Runs `fd -j 4 --one-file-system` at idle priority after a `150 ms` pause (while `plocate` fires at `60 ms`), using native `--and=` multi-term matching so newly created files appear immediately without pegging all CPU cores.

Results are deduplicated across all three sources (canonicalizing `fd` directory trailing slashes), ranked by exactness and path depth, and displayed in an overlay that follows your active Omarchy theme live.

## Requirements

All standard on Omarchy / Arch Linux:

- `fd` (`>= 8.3` for `--and=`)
- `plocate` (with `plocate-updatedb.timer` enabled for PC-wide index)
- `wl-clipboard` (`wl-copy`, `wl-paste`)
- `xdg-utils` (`xdg-open`, `xdg-mime`)
- `glib2` (`gdbus`, optional — used for D-Bus `FileManager1.ShowItems` reveal)

## Install

```bash
omarchy plugin add https://github.com/meowsigma/instant-search.git --enable
```

### Keybinding (`~/.config/hypr/bindings.lua`)

```lua
-- Instant file search overlay
o.bind("SUPER + E", "Instant Search", { panel = "meowsigma.instant-search" })
```

### Instant popup without fade animation (`~/.config/hypr/looknfeel.lua`)

```lua
hl.layer_rule({ match = { namespace = "^instant-search$" }, no_anim = true, animation = "none" })
```

Reload Hyprland after editing:

```bash
hyprctl reload
```

## Controls

| Input | Action |
| :--- | :--- |
| Type / paste (`Ctrl+V`, `Ctrl+Shift+V`, `Shift+Insert`, `Super+V`, middle-click input) | Search filenames or paths (space-separated AND terms) |
| `↑` / `↓`, `Ctrl+P` / `Ctrl+N`, `PageUp` / `PageDown` | Move selection |
| `Enter` or left-click row | Open file or folder (`xdg-open`) |
| `Ctrl+Enter`, right-click row, or folder icon | Reveal item in your file manager |
| `Tab` | Drill into the selected directory (or parent folder) |
| `Ctrl+C` (no text selected), middle-click row, or copy icon | Copy full path to clipboard |
| `Ctrl+H` or `Hidden` pill | Toggle hidden files (`Hidden: auto` turns on automatically for paths like `.config/...`) |
| `Ctrl+U` | Clear query |
| `Esc` | Clear query, or close |

## Optional configuration

Create `~/.config/omarchy/instant-search.json` to override your file manager or exclude large machine-specific archive directories from unscoped full-home live walks (they remain searchable via `plocate` or by typing/pasting their path):

```json
{
  "fileManager": "auto",
  "extraExcludes": [
    "Backups",
    "Archive"
  ]
}
```

Supported `fileManager` values: `"auto"` (default — detects Dolphin or uses D-Bus `org.freedesktop.FileManager1.ShowItems` with `xdg-open` fallback), `"dolphin"`, `"folio"`, `"nautilus"`, `"nemo"`, `"thunar"`, `"xdg-open"`.

## Development & Tests

```bash
omarchy plugin validate .
node --test tests/search_logic.test.mjs
```

## License

[MIT](LICENSE)
