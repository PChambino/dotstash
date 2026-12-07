-- tmux muscle memory: ctrl+b then the tmux key, beside Rex's own cmd shortcuts.
-- A sequence is written "ctrl+b>key"; shifted symbols are shift+ the unshifted
-- key, so | is shift+\ and % is shift+5.

local function prefix(key, action, args)
  rex.bind("ctrl+b>" .. key, action, args)
end

local function must(result, err)
  if result == nil then error(tostring(err), 0) end
  return result
end

local function block_call(session_id, block_id, method)
  return rex.call("block.method", { session_id = session_id, block_id = block_id, method = method })
end

-- The tiled layer's top split, or its only block, so a new split spans the tab.
local function tab_root(view)
  for _, w in ipairs(view.windows) do
    if w.window_id == view.active_window_id then
      for _, layer in ipairs(w.layers) do
        if layer.kind == "tiled" then
          local root = layer.layout
          return root.split and root.split.split_id or root.block_id, w.focused_block_id
        end
      end
    end
  end
end

rex.action{
  name = "split_full",
  title = "Split Tab Edge to Edge",
  args = { direction = "string" },
  run = function(ctx, args)
    local anchor, focused = tab_root(must(rex.session.view{}))
    -- The foreground process follows Claude into a worktree; the shell's
    -- reported pwd covers a process whose cwd can't be read.
    local proc = focused and block_call(ctx.session_id, focused, "process")
    local cwd = proc and proc.foreground and proc.foreground.cwd
    if not cwd and focused then
      local pwd = block_call(ctx.session_id, focused, "pwd")
      cwd = pwd and pwd.pwd and pwd.pwd:match("^file://[^/]*(/.*)$")
    end
    must(rex.session.new_split{
      anchor_id = anchor,
      direction = args.direction,
      side = "after",
      focus = true,
      layout = rex.layout.block{
        flavor = "com.superlogical.terminal.shell",
        options = cwd and { cwd = cwd } or nil,
      },
    })
  end,
}

-- tmux's last-window, across sessions: back to the tab focus was in before.
rex.action{
  name = "last_tab",
  title = "Go to Last Tab",
  run = function(ctx)
    local view = rex.session.view{}
    local moved, err = rex.call("focus_history.reverse", {
      not_window_id = view and view.active_window_id,
    })
    if moved == nil then error(tostring(err), 0) end
    -- The app keeps its own idea of the shown tab: a server-side focus change
    -- alone leaves it behind, so have the app select the tab too.
    if moved.window_id then
      rex.client.queue("session.select", {
        session_id = moved.session_id or ctx.session_id,
        window_id = moved.window_id,
      })
    end
  end,
}

-- tmux's bind -r: after ctrl+b H, more H/J/K/L keep resizing; any other key
-- ends it and does what it normally does.
rex.mode("repeat", { exclusive = false })
rex.action{
  name = "resize_repeat",
  title = "Resize Pane, Repeatable",
  args = { direction = "string" },
  run = function(ctx, args)
    rex.client.queue("pane.resize", { direction = args.direction })
    rex.client.queue("client.mode.enter", { name = "repeat", once = true })
  end,
}

-- tmux's choose-tree -w: every tab of every session, titled by its focused pane.
rex.action{
  name = "pick_tab",
  title = "Pick a Tab",
  args = { list = "boolean?" },
  run = function(ctx, args)
    local items = {}
    for _, s in ipairs(must(rex.call("session.list")).sessions) do
      rex.call("session.attach", { session_id = s.session_id })
      local view = rex.call("session.view", { session_id = s.session_id })
      for i, w in ipairs(view and view.windows or {}) do
        local t = block_call(s.session_id, w.focused_block_id, "title")
        local title = t and t.title ~= "" and t.title or w.label
        local here = s.session_id == ctx.session_id and w.window_id == view.active_window_id
        table.insert(items, {
          id = s.session_id .. " " .. w.window_id,
          title = i .. ": " .. title .. (here and " *" or ""),
          subtitle = s.label,
        })
      end
    end
    if args.list then return items end

    local id = rex.ui.pick{ title = "Go to tab", items = items }
    if not id then return end
    local session_id, window_id = id:match("^(%S+) (%S+)$")
    rex.client.queue("session.select", { session_id = session_id, window_id = window_id })
  end,
}

prefix("ctrl+b", "pane.send_key", { key = "ctrl+b" })

-- Splits; \ and _ span the whole tab, like tmux's -f.
for _, k in ipairs({ "shift+\\", "shift+5" }) do prefix(k, "pane.split.right") end
for _, k in ipairs({ "-", "shift+'" }) do prefix(k, "pane.split.down") end
prefix("\\", "split_full", { direction = "horizontal" })
prefix("shift+-", "split_full", { direction = "vertical" })
prefix("c", "client.tab.new")

-- Panes
local dirs = { left = "h", down = "j", up = "k", right = "l" }
for dir, vi in pairs(dirs) do
  prefix(dir, "pane.focus." .. dir)
  prefix(vi, "pane.focus." .. dir)
  prefix("shift+" .. vi, "resize_repeat", { direction = dir })
  rex.bind("repeat/shift+" .. vi, "resize_repeat", { direction = dir })
  prefix("shift+" .. dir, "pane.move." .. dir)
end
prefix("o", "pane.focus_next")
prefix("z", "pane.zoom")
prefix("x", "pane.close")
prefix("shift+e", "pane.balance")
prefix("shift+[", "pane.move.left")
prefix("shift+]", "pane.move.right")
prefix("shift+2", "pane.move_to_tab")
prefix("shift+1", "pane.move_to_new_tab")
prefix("[", "pane.copy_mode.enter")

-- r: keep resizing with arrows or hjkl until escape, like tmux's repeat.
rex.mode("resize", { exclusive = true })
prefix("r", "client.mode.enter", { name = "resize" })
for dir, vi in pairs(dirs) do
  rex.bind("resize/" .. dir, "pane.resize", { direction = dir })
  rex.bind("resize/" .. vi, "pane.resize", { direction = dir })
end
rex.bind("resize/=", "pane.balance")
rex.bind("resize/escape", "client.mode.exit")
rex.bind("resize/enter", "client.mode.exit")

-- Tabs
prefix("n", "client.tab.next")
prefix("p", "client.tab.previous")
prefix("b", "last_tab")
prefix("w", "pick_tab")
for i = 1, 9 do prefix(tostring(i), "client.tab.goto", { index = i }) end
prefix("shift+,", "client.tab.move.backward")
prefix("shift+.", "client.tab.move.forward")
prefix(",", "client.tab.rename")
prefix("shift+7", "client.tab.close")

-- Sessions
prefix("s", "session.switch")
prefix("shift+9", "session.previous")
prefix("shift+0", "session.next")
prefix("shift+4", "session.rename")
prefix("d", "client.window.close")
