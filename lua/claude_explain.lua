-- Ask Claude about code: `claude -p` with read-only tools, answer in a float.
--   explain(visual): explain the selection, or the function under the cursor
--   ask(visual):     prompt for a question about the selection / symbol under the cursor
--   focus():         show / hide the float (asks a new question if there is no conversation)
--   jump():          move into the float, or back to the code when already in it
-- In the float: <CR> follow-up, n new question (same code), o continue in the Claude Code CLI,
-- gf jump to the file:line under the cursor, q / <Esc> hide. Each conversation is a real session named "nvim popup: …" in `claude --resume`.
local M = {}

local MODEL_EXPLAIN = "sonnet" -- <leader>aC
local MODEL_ASK = "opus"       -- <leader>ac and every follow-up
local MAX_WIDTH = 84
local SPINNER = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local BRIEF = "Give the direct answer first, in at most 5 short lines total, with no preamble. "
  .. "Cite file:line. Leave out background and caveats unless they change the answer; "
  .. "I will ask a follow-up if I want more. "
  .. "You may read and search this repository for context. Do not ask me questions."

local current -- the latest conversation (its float may be hidden)

math.randomseed(vim.uv.hrtime())
local function uuid()
  return (("xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"):gsub("[xy]", function(c)
    return ("%x"):format(c == "x" and math.random(0, 15) or math.random(8, 11))
  end))
end

local function win_open(conv)
  return conv.win ~= nil and vim.api.nvim_win_is_valid(conv.win)
end

-- Small floating input box (at the cursor unless cfg says otherwise).
-- <CR> sends, <Esc> (normal mode) cancels.
local function input(title, on_submit, cfg)
  local from = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = "wipe"
  cfg = cfg or vim.lsp.util.make_floating_popup_options(math.min(70, vim.o.columns - 6), 1, {})
  cfg = vim.tbl_extend("force", cfg, {
    style = "minimal", border = "rounded", height = 1,
    title = " " .. title .. " ", footer = " ⏎ send · esc cancel ", footer_pos = "right",
  })
  local win = vim.api.nvim_open_win(buf, true, cfg)
  pcall(function() require("cmp").setup.buffer({ enabled = false }) end)
  local function close()
    vim.cmd("stopinsert")
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
    if vim.api.nvim_win_is_valid(from) then vim.api.nvim_set_current_win(from) end
  end
  vim.keymap.set({ "n", "i" }, "<CR>", function()
    local text = vim.trim(table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), " "))
    close()
    if text ~= "" then on_submit(text) end
  end, { buffer = buf })
  for _, key in ipairs({ "<Esc>", "q" }) do
    vim.keymap.set("n", key, close, { buffer = buf, nowait = true })
  end
  vim.cmd("startinsert")
end

-- Input box just below the answer float, same width.
local function input_below(conv, title, on_submit)
  local c = vim.api.nvim_win_get_config(conv.win)
  input(title, on_submit, { relative = "win", win = conv.win, row = c.height + 1, col = -1, width = c.width })
end

local function thinking(conv)
  local secs = math.floor((vim.uv.now() - conv.started) / 1000)
  local frame = SPINNER[math.floor(vim.uv.now() / 100) % #SPINNER + 1]
  return ("%s *Thinking… %ds*"):format(frame, secs)
end

local function set_lines(conv, first, lines)
  vim.bo[conv.buf].modifiable = true
  vim.api.nvim_buf_set_lines(conv.buf, first, -1, false, lines)
  vim.bo[conv.buf].modifiable = false
end

-- Write the conversation into its buffer. With `open`, or when the float is already showing,
-- also (re)open and size the float: top corner on the opposite side of the screen from the
-- cursor, so it does not cover the code in question.
local function render(conv, open)
  local lines, last = {}, 1
  for i, turn in ipairs(conv.turns) do
    if i > 1 then vim.list_extend(lines, { "", "---", "" }) end
    last = #lines + 1
    if turn.show_q then vim.list_extend(lines, { "> **You:** " .. turn.q, "" }) end
    vim.list_extend(lines, vim.split(turn.a or thinking(conv), "\n", { plain = true }))
  end

  if not conv.buf then
    conv.buf = vim.api.nvim_create_buf(false, true)
    vim.bo[conv.buf].bufhidden = "hide"
    vim.keymap.set("n", "<CR>", function() M.follow_up() end, { buffer = conv.buf })
    vim.keymap.set("n", "n", function() M.new_question() end, { buffer = conv.buf, nowait = true })
    vim.keymap.set("n", "o", function() M.open_cli() end, { buffer = conv.buf, nowait = true })
    vim.keymap.set("n", "gf", function() M.goto_ref() end, { buffer = conv.buf })
    for _, key in ipairs({ "q", "<Esc>" }) do
      vim.keymap.set("n", key, "<cmd>close<CR>", { buffer = conv.buf, nowait = true })
    end
  end
  set_lines(conv, 0, lines)
  if not (open or win_open(conv)) then return end

  local width = 56
  for _, l in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(l)) end
  width = math.min(width, MAX_WIDTH, vim.o.columns - 6)
  if not win_open(conv) then
    local right = vim.fn.screenpos(0, vim.fn.line("."), vim.fn.col(".")).col <= vim.o.columns / 2
    conv.win = vim.api.nvim_open_win(conv.buf, true, {
      relative = "editor", style = "minimal", border = "rounded",
      anchor = right and "NE" or "NW", row = 1, col = right and vim.o.columns or 0,
      width = width, height = 1, title = " Claude ",
      footer = " ⏎ follow up · n new · o CLI · gf jump · q hide ", footer_pos = "right",
    })
    vim.wo[conv.win].wrap = true
    vim.wo[conv.win].linebreak = true
    vim.bo[conv.buf].filetype = "markdown"
  end
  vim.api.nvim_win_set_config(conv.win, { width = width })
  local height = vim.api.nvim_win_text_height(conv.win, {}).all
  vim.api.nvim_win_set_config(conv.win, { height = math.min(height, math.floor(vim.o.lines * 0.7)) })
  vim.api.nvim_win_set_cursor(conv.win, { last, 0 })
  vim.api.nvim_win_call(conv.win, function() vim.cmd("normal! zt") end)
end

-- Line range to send: the visual selection, else the enclosing function, else the cursor line.
local function target(visual)
  if visual then
    local s, e = vim.fn.line("v"), vim.fn.line(".")
    if s > e then s, e = e, s end
    return s, e, "code"
  end
  pcall(function() vim.treesitter.get_parser(0):parse() end)
  local ok, node = pcall(vim.treesitter.get_node)
  while ok and node do
    local t = node:type()
    if (t:find("function") or t:find("method"))
      and (t:find("definition") or t:find("declaration") or t:find("item")) then
      local s, _, e = node:range()
      return s + 1, e + 1, "function"
    end
    node = node:parent()
  end
  local l = vim.fn.line(".")
  return l, l, "line"
end

-- Snapshot of what the question is about, taken before any async prompt.
local function context(visual)
  local s, e, kind = target(visual)
  local file = vim.api.nvim_buf_get_name(0)
  local dir = file ~= "" and vim.fs.dirname(file) or vim.fn.getcwd()
  return {
    visual = visual, kind = kind, s = s, e = e, file = file,
    root = vim.fs.root(dir, ".git") or dir,
    ft = vim.bo.filetype,
    code = table.concat(vim.api.nvim_buf_get_lines(0, s - 1, e, false), "\n"),
    symbol = vim.fn.expand("<cword>"),
    line = vim.fn.line("."),
  }
end

-- Ask the newest question. The first turn creates the named session; later turns resume it.
local function send(conv, model)
  local ctx, turns = conv.ctx, conv.turns
  local q = turns[#turns].q
  local args = { "claude", "-p", "--model", model, "--tools", "Read,Grep,Glob", "--strict-mcp-config" }
  local prompt
  if #turns == 1 then
    vim.list_extend(args, { "--session-id", conv.id, "--name", "nvim popup: " .. conv.name })
    if not ctx.visual and ctx.symbol ~= "" and turns[1].show_q then
      q = ("%s\n\nMy cursor is on `%s` at line %d."):format(q, ctx.symbol, ctx.line)
    end
    prompt = ("File: %s (lines %d-%d)\n```%s\n%s\n```\n\n%s\n\n%s"):format(
      ctx.file, ctx.s, ctx.e, ctx.ft, ctx.code, q, BRIEF)
  else
    vim.list_extend(args, { "--resume", conv.id })
    prompt = q .. "\n\n" .. BRIEF
  end

  conv.pending, conv.started = true, vim.uv.now()
  render(conv, #turns == 1)
  -- animate the "Thinking…" line (always the last line while pending)
  local timer = vim.uv.new_timer()
  timer:start(100, 100, vim.schedule_wrap(function()
    if conv.pending and not conv.closed then
      set_lines(conv, -2, { thinking(conv) })
    elseif not timer:is_closing() then
      timer:stop()
      timer:close()
    end
  end))
  conv.job = vim.system(args, { text = true, cwd = ctx.root, stdin = prompt }, function(r)
    vim.schedule(function()
      conv.pending, conv.job = false, nil
      if conv.closed then return end
      turns[#turns].a = r.code == 0 and vim.trim(r.stdout)
        or ("claude failed (exit %d):\n%s%s"):format(r.code, r.stderr or "", r.stdout or "")
      render(conv)
      if not win_open(conv) then
        vim.notify("Claude answered (<leader>aa to view)", vim.log.levels.INFO, { title = "Claude" })
      end
    end)
  end)
end

-- Replace the current conversation (if any) with a new one.
local function start(ctx, model, question, show_q)
  local old = current
  if old then
    old.closed = true
    if old.job then old.job:kill(15) end
    if win_open(old) then vim.api.nvim_win_close(old.win, true) end
    if vim.api.nvim_buf_is_valid(old.buf) then vim.api.nvim_buf_delete(old.buf, { force = true }) end
  end
  local where = ("%s:%d"):format(vim.fs.basename(ctx.file), ctx.s)
  current = {
    ctx = ctx, id = uuid(), turns = { { q = question, show_q = show_q } },
    name = (show_q and (question:sub(1, 50) .. " · ") or "explain ") .. where,
  }
  send(current, model)
end

local function leave_visual()
  vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "n", false)
end

function M.explain(visual)
  local ctx = context(visual)
  if visual then leave_visual() end
  start(ctx, MODEL_EXPLAIN, ctx.kind == "function" and "Explain what this function does."
    or "Explain what this code does.", false)
end

function M.ask(visual)
  local ctx = context(visual)
  if visual then leave_visual() end
  input("Ask Claude", function(q) start(ctx, MODEL_ASK, q, true) end)
end

function M.follow_up()
  local conv = current
  if not conv then return end
  if conv.pending then return vim.notify("Claude is still answering…", vim.log.levels.WARN) end
  input_below(conv, "Follow up", function(q)
    if conv.closed then return end
    conv.turns[#conv.turns + 1] = { q = q, show_q = true }
    send(conv, MODEL_ASK)
  end)
end

-- Clear the conversation and ask a fresh question about the same code.
function M.new_question()
  local conv = current
  if not conv then return end
  input_below(conv, "New question", function(q) start(conv.ctx, MODEL_ASK, q, true) end)
end

-- Continue this conversation in the full Claude Code CLI (new tmux window, else a terminal tab).
function M.open_cli()
  local conv = current
  if not conv then return end
  if conv.pending then return vim.notify("Claude is still answering…", vim.log.levels.WARN) end
  if win_open(conv) then vim.api.nvim_win_close(conv.win, true) end
  local cmd = { vim.fn.exepath("claude"), "--resume", conv.id }
  if vim.env.TMUX then
    vim.system({ "tmux", "new-window", "-c", conv.ctx.root, "-n", "claude", table.concat(cmd, " ") })
  else
    vim.cmd("tabnew")
    vim.fn.jobstart(cmd, { term = true, cwd = conv.ctx.root })
    vim.cmd("startinsert")
  end
end

-- Resolve a path Claude cited: absolute, relative to the repo root or the asked-about file's
-- directory, or a bare file name found somewhere in the repo.
local function resolve(ctx, path)
  path = path:gsub("%.$", "")
  if not path:find("%.%a") then return nil end
  for _, p in ipairs({ path, ctx.root .. "/" .. path, vim.fs.dirname(ctx.file) .. "/" .. path }) do
    if vim.fn.filereadable(p) == 1 then return p end
  end
  if not path:find("/") then
    return vim.fs.find(path, { path = ctx.root, type = "file", limit = 1 })[1]
  end
end

-- Jump to the file:line reference under the cursor, in the window the float was opened from.
-- Handles `src/a.cpp:399-408`, `src/a.cpp:234`, and a bare `:264` / `2453` after an earlier file.
function M.goto_ref()
  local conv = current
  if not conv then return end
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local lines = vim.api.nvim_buf_get_lines(0, 0, row, false)
  local line = lines[row]
  local PATH = "[%w_%-%./]"
  local s, e = col + 1, col + 1
  if not line:sub(s, s):find(PATH) then return vim.notify("No file reference under cursor", vim.log.levels.WARN) end
  while s > 1 and line:sub(s - 1, s - 1):find(PATH) do s = s - 1 end
  while e < #line and line:sub(e + 1, e + 1):find(PATH) do e = e + 1 end
  local tok = line:sub(s, e)

  local file, lnum = nil, tok:match("^(%d+)%-?%d*$")
  if lnum then
    -- a line number: the file is the nearest one named before it
    lines[row] = line:sub(1, s - 1)
    for r = row, 1, -1 do
      for cand in lines[r]:gmatch(PATH .. "+") do
        file = resolve(conv.ctx, cand) or file
      end
      if file then break end
    end
  else
    file, lnum = resolve(conv.ctx, tok), line:sub(e + 1):match("^:(%d+)") or 1
  end
  if not file then return vim.notify("No file reference under cursor", vim.log.levels.WARN) end

  local win = vim.fn.win_getid(vim.fn.winnr("#"))
  if win == 0 or vim.api.nvim_win_get_config(win).relative ~= "" then
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative == "" then win = w break end
    end
  end
  vim.api.nvim_set_current_win(win)
  vim.cmd.edit(vim.fn.fnameescape(file))
  vim.api.nvim_win_set_cursor(win, { math.min(tonumber(lnum), vim.api.nvim_buf_line_count(0)), 0 })
  vim.cmd("normal! zz")
end

-- Show or hide the Claude float. With no conversation yet, ask a new question instead.
function M.focus()
  local conv = current
  if not conv then return M.ask(false) end
  if win_open(conv) then
    vim.api.nvim_win_close(conv.win, true)
  else
    render(conv, true)
  end
end

-- Jump into the Claude float (showing it if hidden), or back to the code when already in it.
function M.jump()
  local conv = current
  if not conv then return M.ask(false) end
  if not win_open(conv) then
    render(conv, true)
  elseif vim.api.nvim_get_current_win() == conv.win then
    vim.cmd("wincmd p")
  else
    vim.api.nvim_set_current_win(conv.win)
  end
end

return M
