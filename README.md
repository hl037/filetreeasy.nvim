# filetreeasy.nvim

File tree plugin built on [treeasy.nvim](https://github.com/hl037/treeasy.nvim).

Reference: `:help filetreeasy`.

## Requirements

- Neovim 0.10+
- treeasy.nvim (with `tree.reconcile`)
- (optional) nvim-web-devicons

## Installation


Using [lazy.nvim](https://github.com/folke/lazy.nvim):
```lua
{
  "hl037/filetreeasy.nvim",
  dependencies = {
    "hl037/treeasy.nvim",
    { "nvim-tree/nvim-web-devicons", optional = true },
  },
  config = function()
    require("filetreeasy").setup()
  end,
}
```

Using [packer.nvim](https://github.com/wbthomason/packer.nvim):
```lua
use {
  "hl037/filetreeasy.nvim",
  requires = {
    "hl037/treeasy.nvim",
    { "nvim-tree/nvim-web-devicons", opt = true },
  },
  config = function()
    require("filetreeasy").setup()
  end,
}
```

Using [vim-plug](https://github.com/junegunn/vim-plug):
```vim
Plug 'hl037/treeasy.nvim'
Plug 'hl037/filetreeasy.nvim'
" optional:
Plug 'nvim-tree/nvim-web-devicons'
```
Then in your `init.lua`:
```lua
require("filetreeasy").setup()
```


## Setup

`setup()` must be called explicitly — it registers all commands and installs autocmds. All options are optional.

```lua
-- Minimal: use all defaults
require("filetreeasy").setup()

-- Full example
require("filetreeasy").setup({
  width    = 12,
  side     = "left",    -- "left" | "right"
  devicons = false,     -- opt-in: requires nvim-web-devicons
  icons    = {
    dir_open   = "▾ ",
    dir_closed = "▸ ",
    file       = "",
    modified   = "●",
  },

  buffer_sync            = true,   -- auto-reveal current file in tree on BufEnter
  auto_close_empty_roots = false,  -- remove alt roots when all their buffers close
  watch_delay            = 100,    -- debounce delay (ms) of directory watchers
  path_mode              = "absolute",  -- or "relative": yanked paths and link targets
  collapse_alt_on_switch = false,  -- collapse alt roots when switching to another root

  -- File clipboard keys per mode ("n" normal, "x" visual): a key, a list of
  -- keys, or false
  clipboard_keys = {
    yank   = { n = "yy", x = "y" },
    cut    = { n = "dd", x = "d" },
    paste  = { n = "p" },
    cancel = { n = { "<Esc>", "<C-c>" } },
  },

  plugins = {
    require("filetreeasy.plugins.git"),
    require("filetreeasy.plugins.pick_win"),
  },
})
```

## Commands

| Command | Description |
|---|---|
| `FileTreeOpen` | Open the tree |
| `FileTreeClose` | Close the tree |
| `FileTreeToggle` | Toggle the tree |
| `FileTreeFocus` | Focus the tree window |
| `FileTreeReveal` | Reveal current file in tree |
| `FileTreeSetRoot [path]` | Replace all roots with a single main root (default: cwd) |
| `FileTreeRootAdd [path]` | Add a root (default: cwd) |
| `FileTreeRootRemove [path]` | Remove a root (default: cwd) |

## Keymaps (inside the tree)

| Key | Action |
|---|---|
| `<CR>` | Toggle expand / open file |
| `<LeftRelease>` | Click |
| `<S-CR>` | Expand/collapse recursively |
| `m` | FS operations menu |
| `yy` / `y` (visual) | Yank the paths of the files |
| `dd` / `d` (visual) | Cut the files |
| `p` | Paste the files of the register in the directory under the cursor |
| `<Esc>` / `<C-c>` | Cancel the pending cut |

These keymaps can be overridden before `setup()` via `treeasy.set_keymap("filetreeasy", {...})`, except the clipboard ones, set by the `clipboard_keys` option.

## Tree structure

```
FileTreeasy.nvim [abs]    ← plugin header, [abs] / [rel] = path mode
/path/to/project          ← main root (non-deletable)
  src/
    main.lua
/other/path               ← alt root (added by reveal or FileTreeRootAdd)
  [X] /other/path         ← [X] button closes root + its buffers
  file.lua
```

The root registry is global and survives closing the tree. When it is empty, opening the tree adds the cwd as main root. When navigating to a file outside all known roots, the file's parent directory is added as an **alt root** (collapsible, with `[X]` to close). Alt roots are also added from the global root registry if a match is found there.

Directories are watched while they are displayed: changes on disk show up automatically (debounced by `watch_delay`, 100 ms by default). Reloading a directory keeps the open state of its subdirectories. A collapsed directory is no longer watched and is reloaded when opened again.

To follow a project switch, replace the roots before opening the tree, e.g. with a project manager emitting `User ProjectChanged`:

```lua
vim.api.nvim_create_autocmd("User", {
  pattern  = "ProjectChanged",
  callback = function()
    require("filetreeasy").set_root(vim.fn.getcwd())
    vim.cmd("FileTreeOpen")
  end,
})
```

## FS Operations (`m`)

Popup menu with single-key shortcuts — no Enter needed:

| Key | Action |
|---|---|
| `a` | Add file or dir (trailing `/` = dir) |
| `m` | Move / rename |
| `d` | Delete (with confirmation) |
| `c` | Copy |
| `t` | Link to (`ln -s this link_location`) |
| `f` | Link from (`ln -s target here`) |
| `y` | Yank the path (see [File clipboard](#file-clipboard-yy-dd-p)) |
| `x` | Cut |
| `Y` | Yank the paths of the directory entries (directories only) |
| `X` | Cut the directory entries (directories only) |
| `q` / `Esc` | Close menu |

The yank and cut items use the register given before `m` (`"am`).

All items but delete open a [path popup](#path-popup):

- add: one path per line, a trailing `/` creates a directory; starts with the directory of the node,
- move, copy, link to: the destination (the link for link to), starting from the full path of the file,
- link from: one target per line, each link is created in the directory of the node under the name of its target.

## File clipboard (`yy`, `dd`, `p`)

Yank (`yy`, with a count: `3yy`; `y` in visual mode) writes the absolute paths of the files to the register given before the command, like a text yank: `"ayy`, `"+y`. Cut (`dd`, `3dd`; `d` in visual mode) does the same and marks the files as pending (gray, struck through, color `cut`). `<Esc>` or `<C-c>` in the tree cancels the pending cut. A directory and files below it selected together count as the directory alone.

Paste (`p`, `"ap`) reads the paths of the register and opens a [path popup](#path-popup) listing the destination paths in the directory under the cursor (the directory itself, or the parent of a file), one line per source (an empty line skips its source). The files are **moved** when the register holds exactly the paths of the pending cut (same paths, same order), and **copied** otherwise. A move of pending paths ends the pending cut.

## Path mode (`[abs]` / `[rel]`)

The button of the tree header (click, or `<CR>` on the header line) toggles the path mode, initially the `path_mode` option:

- `[abs]`: yank writes absolute paths, links hold absolute targets,
- `[rel]`: yank writes paths relative to the cwd (paths outside it stay absolute), links hold targets relative to their directory; the link popups show `(relative)` in their title.

Paste accepts both: relative paths of the register are taken from the cwd.

## Path popup

Paste and the fs menu items edit their paths in a popup, one path per line. It opens in insert mode at the end of the last line and grows with its lines (`o` adds one). Relative paths are taken from the directory of the source, or from the directory of the node for add and link from. The status of each line is shown after it and updated while editing: the source, `⚠ overwrites` for an existing destination, `⚠ missing target` for a link, `✗ <reason>` for an invalid line (existing path for add, destination equal to its source, inside or containing it, duplicated, overlapping another source, missing line).

- `<CR>` (normal and insert mode), `:w` or `[Save]` applies the lines; with an invalid line the popup stays open,
- `:q`, `[Cancel]` or leaving the popup discards them.

An existing destination is deleted first, then replaced (a directory is replaced, not merged); a modified buffer below it prevents this.

## Symlinks

Displayed in italic with their target: `name -> /path/to/target`. Followed transparently for directory traversal.

## Pick window (`[♠]`)

Each file has a `[♠]` button. Click it to arm pick-window mode — button becomes `[[♠]]`. Then click any edit window to open the file there. Click again or interact with any other node to cancel.

## Git plugin (`filetreeasy.plugins.git`)

Enabled by default. Runs `git status --porcelain` asynchronously — no dependencies. Untracked and ignored directories are reported as a whole (their content is not listed). Statuses are refreshed on `BufWritePost`, `FocusGained`, `ShellCmdPost`, `TermLeave`, file changes in the tree and changes inside the repository's git directory (staging, commit, checkout made outside Neovim).

| Status | Icon | Color |
|---|---|---|
| staged | ● | green |
| modified | ✚ | yellow |
| deleted | ✖ | red |
| renamed | ➜ | purple |
| untracked | ? | cyan |
| ignored | ◌ | gray |
| conflict | ═ | red + underline on filename |

The icon is the clickable area `git_status` of the label (`ctx.areas` of a
`click` plugin handler), and `node._git_status` holds the status of a node
(`false` without status), for plugins acting on it.

## Roots API

```lua
local ft = require("filetreeasy")
ft.set_root("/some/path")                  -- replace every root, update open trees
ft.main_root()                             -- first main root, or nil
ft.roots().add("/some/path")               -- main root
ft.roots().add("/other", { alt = true })   -- alt root
ft.roots().remove("/some/path")
ft.roots().get()     -- list of root paths
ft.roots().entries() -- list of { path, alt }
ft.reload()          -- update open trees to match the registry
ft.replace_root(old, new, { keep_state = true })
                     -- roots equal to or below old move below new (same kind
                     -- and position); open directories and cursor follow
ft.roots().add("/x", { alt = true, pinned = true })
                     -- pinned alt root: never auto collapsed / auto closed
ft.on("dir_open", function(node, view) end)      -- returns an unsubscribe fn
ft.on("dir_collapse", function(node, view) end)
ft.each_view(function(view) end)                 -- every open tree view
ft.find_nodes(view, path)                        -- loaded nodes with that path
```

`reload()` keeps the sections whose root is unchanged as they are (open state, loaded content).

## Plugin system

Each plugin exposes `init(view)` and optionally `teardown(view)`, called when the tree buffer is wiped out (tree closed). `teardown` must release everything `init` created (autocmds, timers...). Watches registered on `fte.watcher` are released by the core.

```lua
function MyPlugin.init(view)
  local fte = view._filetreeasy

  -- Default colors: declared in MyPlugin.default_colors (see below).

  -- Private state.
  fte.my_plugin = { ... }

  -- Label pipeline (left to right, each fn(node, label, view) -> label).
  table.insert(fte.label_fns, function(node, label, view) ... end)

  -- Treeasy event handlers (return true to stop propagation; a click on a
  -- directory handled by a plugin does not toggle it).
  local ph = fte.plugin_handlers
  if not ph.click then ph.click = {} end
  table.insert(ph.click, function(node, view, ctx) ... end)

  -- Filetreeasy hooks.
  table.insert(fte.hooks.fs_change,    function(dir_path) ... end)
  table.insert(fte.hooks.root_change,  function() ... end)

  -- Loaded nodes by path: fte.nodes[path] = { [node] = true, ... }
end

function MyPlugin.teardown(view)
  -- release what init created
end

MyPlugin.default_colors = {
  my_color = { fg = "#..." },
}
```

`require("filetreeasy.path_popup").open(mode)` opens the path popup of the
file operations for another operation: `mode = { title, lines, check, run }`,
where `check(lines)` returns one row `{ note, warn, error, op }` per line and
`run(ops)` applies the `op` of the rows and returns a summary message (see the
top of `path_popup.lua`).

`default_colors` is merged at class setup time (before first open): the core and plugin default colors fill the names missing from the colors set with `treeasy.set_colors("filetreeasy", {...})`, which are kept.
