-- :TsFlatten shows the type under the cursor as one flat object, e.g. `Pick<User, "a"> & B` -> `{ a: ...; b: ... }`.
-- How: temporarily add `type __Flat = { [K in keyof (X)]: (X)[K] } & {}` to the top of tsserver's copy of the file,
-- ask for its hover text, then remove it again. The Neovim buffer is never touched.

local VALUE_KINDS = { const = true, let = true, var = true, parameter = true, ["local var"] = true }

-- Returns the flattened type text for the word under the cursor, or nil after showing a warning.
-- full = true shows every field; otherwise long types end with "... N more ..." like a normal hover.
local function flatten(full)
	local buf = vim.api.nvim_get_current_buf()
	local client = vim.lsp.get_clients({ bufnr = buf, name = "ts_ls" })[1]
	if not client then
		vim.notify("TsFlatten: ts_ls is not attached to this buffer", vim.log.levels.WARN)
		return
	end

	local file = vim.api.nvim_buf_get_name(buf)
	local function tsserver(command, args)
		args = vim.tbl_extend("force", { file = file }, args)
		local res = client:request_sync("workspace/executeCommand", {
			command = "typescript.tsserverRequest",
			arguments = { command, args },
		}, 3000, buf)
		return res and res.result and res.result.body
	end

	local word = vim.fn.expand("<cword>")
	if not word:match("^[%a_$][%w_$]*$") then
		vim.notify("TsFlatten: put the cursor on a type or variable name", vim.log.levels.WARN)
		return
	end

	-- Variables need `typeof` to be turned into their type.
	local cursor = vim.api.nvim_win_get_cursor(0)
	local info = tsserver("quickinfo", { line = cursor[1], offset = cursor[2] + 1 })
	local target = (info and VALUE_KINDS[info.kind]) and ("typeof " .. word) or word

	local probe = ("type __Flat = { [K in keyof (%s)]: (%s)[K] } & {};\n"):format(target, target)
	tsserver("change", { line = 1, offset = 1, endLine = 1, endOffset = 1, insertString = probe })
	local ok, result
	if full then
		-- tsserver cuts hovers short ("... 26 more ..."). Lift the limit just for this request.
		-- - It must be set per file: ts_ls's own per-file settings override global ones.
		-- - Per-file configure crashes tsserver without formatOptions; {} is merged, so it changes nothing.
		-- - TypeScript only applies maximumHoverLength when verbosityLevel is also set, so pass 0.
		local function set_limit(n)
			tsserver("configure", { formatOptions = {}, preferences = { maximumHoverLength = n } })
		end
		set_limit(1000000)
		ok, result = pcall(tsserver, "quickinfo", { line = 1, offset = 6, verbosityLevel = 0 })
		set_limit(500)
	else
		ok, result = pcall(tsserver, "quickinfo", { line = 1, offset = 6 })
	end
	tsserver("change", { line = 1, offset = 1, endLine = 2, endOffset = 1, insertString = "" })

	local text = ok and result and result.displayString
	if not text or text:match("^type __Flat = {}$") then
		vim.notify("TsFlatten: could not flatten `" .. word .. "`", vim.log.levels.WARN)
		return
	end

	return (text:gsub("^type __Flat", "type " .. word))
end

local function show_float()
	local text = flatten()
	if not text then
		return
	end
	local lines = vim.list_extend({ "```typescript" }, vim.split(text, "\n"))
	table.insert(lines, "```")
	vim.lsp.util.open_floating_preview(lines, "markdown", { border = "rounded", focus_id = "ts-flatten" })
end

-- Opens the result in a scratch buffer on the right. Press q to close it.
local function show_split()
	local text = flatten(true)
	if not text then
		return
	end
	vim.cmd("botright vnew")
	local buf = vim.api.nvim_get_current_buf()
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].swapfile = false
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(text, "\n"))
	vim.bo[buf].modified = false
	vim.bo[buf].filetype = "typescript"
	vim.keymap.set("n", "q", "<cmd>close<cr>", { buffer = buf, desc = "Close flattened type" })
end

return {
	plugins = {},
	setup = function()
		vim.api.nvim_create_autocmd("FileType", {
			group = vim.api.nvim_create_augroup("config-typescript", { clear = true }),
			pattern = { "typescript", "typescriptreact" },
			callback = function(event)
				vim.api.nvim_buf_create_user_command(event.buf, "TsFlatten", show_float, {
					desc = "Show the type under the cursor as one flat object",
				})
				vim.api.nvim_buf_create_user_command(event.buf, "TsFlattenSplit", show_split, {
					desc = "Open the flattened type under the cursor in a split",
				})
				vim.keymap.set("n", "gK", show_float, { buffer = event.buf, desc = "Flatten type under cursor" })
				vim.keymap.set("n", "gS", show_split, { buffer = event.buf, desc = "Flatten type under cursor (split)" })
			end,
		})
	end,
}
