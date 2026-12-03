-- :TsFlatten shows the type under the cursor as one flat object, e.g. `Pick<User, "a"> & B` -> `{ a: ...; b: ... }`.
-- How: temporarily add `type __Flat = { [__K in keyof (X)]: (X)[__K] } & {};` to tsserver's copy of the file,
-- ask for its hover text, then remove it again. The Neovim buffer is never touched.

local VALUE_KINDS = { const = true, let = true, var = true, parameter = true, ["local var"] = true }
local FUNCTION_NODES = {
	function_declaration = true,
	function_expression = true,
	arrow_function = true,
	method_definition = true,
	generator_function = true,
	generator_function_declaration = true,
}

-- Returns `s` from the "<" at index `i` to its matching ">", e.g. "<T, Array<U>>". Ignores the ">" in "=>".
local function angle_group(s, i)
	if s:sub(i, i) ~= "<" then
		return nil
	end
	local depth = 0
	for j = i, #s do
		local c = s:sub(j, j)
		if c:match("[<%(%[{]") then
			depth = depth + 1
		elseif c:match("[%)%]}]") or (c == ">" and s:sub(j - 1, j - 1) ~= "=") then
			depth = depth - 1
			if depth == 0 then
				return s:sub(i, j)
			end
		end
	end
end

-- "<T extends Meta, const U = string>" -> "<T, U>"
local function param_names(params)
	local names, depth, part, prev = {}, 0, "", ""
	for c in (params:sub(2, -2) .. ","):gmatch(".") do
		if c:match("[<%(%[{]") then
			depth = depth + 1
		elseif c:match("[%)%]}]") or (c == ">" and prev ~= "=") then
			depth = depth - 1
		end
		if c == "," and depth == 0 then
			local name = part:gsub("^%s*const%s+", ""):gsub("^%s*in%s+", ""):gsub("^%s*out%s+", "")
			table.insert(names, name:match("^%s*([%a_$][%w_$]*)"))
			part = ""
		else
			part = part .. c
		end
		prev = c
	end
	return "<" .. table.concat(names, ", ") .. ">"
end

-- Where to put the temporary line: right after the "{" of the function the cursor is in, so its parameters,
-- local variables and type parameters (T) are visible. Outside functions: the top of the file.
-- Returns tsserver's 1-based line and UTF-16 offset.
local function insert_point(buf, cursor)
	local ok, node = pcall(function()
		vim.treesitter.get_parser(buf):parse()
		return vim.treesitter.get_node({ bufnr = buf, pos = { cursor[1] - 1, cursor[2] }, ignore_injections = true })
	end)
	while ok and node do
		local body = FUNCTION_NODES[node:type()] and node:field("body")[1]
		if body and body:type() == "statement_block" then
			local row, col = body:start()
			local text = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
			return row + 1, vim.str_utfindex(text, "utf-16", col + 1) + 1
		end
		node = node:parent()
	end
	return 1, 1
end

-- Returns the flattened type text for the name under the cursor, or nil after showing a warning.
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

	-- The name under the cursor, and what follows it on the line.
	local cursor = vim.api.nvim_win_get_cursor(0)
	local line_text = vim.api.nvim_get_current_line()
	local word, word_end, is_declaration
	for s, e in line_text:gmatch("()[%a_$][%w_$]*()") do
		if s <= cursor[2] + 1 and cursor[2] + 1 < e then
			word, word_end = line_text:sub(s, e - 1), e
			local before = line_text:sub(1, s - 1)
			for _, keyword in ipairs({ "type", "interface", "class" }) do
				is_declaration = is_declaration or before:match("%f[%w_$]" .. keyword .. "%s+$") ~= nil
			end
			break
		end
	end
	if not word then
		vim.notify("TsFlatten: put the cursor on a type or variable name", vim.log.levels.WARN)
		return
	end

	local info = tsserver("quickinfo", { line = cursor[1], offset = cursor[2] + 1 })
	local target, label, params, comment
	if info and VALUE_KINDS[info.kind] then
		-- Variables need `typeof` to be turned into their type.
		target, label = "typeof " .. word, word
	else
		-- On `type Box<T>` itself, `<T>` declares parameters; it isn't arguments.
		local args = not is_declaration and angle_group(line_text, word_end)
		if args then
			-- Cursor on `Box` in `Box<string>`: flatten `Box<string>`.
			-- `type Box<string> = ...` isn't valid code, so the arguments go in a comment above it.
			target, label, comment = word .. args, word, "// " .. word .. args .. "\n"
		else
			-- Generic declaration like `type Box<T>`: keep T, so `type __Flat<T> = ... Box<T> ...`.
			local display = info and info.displayString or ""
			local at = display:find(" " .. word .. "<", 1, true)
			params = at and angle_group(display, at + 1 + #word)
			target, label = params and (word .. param_names(params)) or word, word
		end
	end

	-- `__K`, not `K`: a type parameter named K would be shadowed by the loop variable.
	local probe = ("type __Flat%s = { [__K in keyof (%s)]: (%s)[__K] } & {};"):format(params or "", target, target)
	local probe_len = vim.str_utfindex(probe, "utf-16")
	local line, offset = insert_point(buf, cursor)
	tsserver("change", { line = line, offset = offset, endLine = line, endOffset = offset, insertString = probe })

	-- tsserver cuts hovers short ("... 26 more ..."). For `full`, lift the limit just for this request.
	-- - It must be set per file: ts_ls's own per-file settings override global ones.
	-- - Per-file configure crashes tsserver without formatOptions; {} is merged, so it changes nothing.
	-- - TypeScript only applies maximumHoverLength when verbosityLevel is also set, so pass 0.
	local function set_limit(n)
		tsserver("configure", { formatOptions = {}, preferences = { maximumHoverLength = n } })
	end
	if full then
		set_limit(1000000)
	end
	local ok, text, problem = pcall(function()
		local quick = tsserver("quickinfo", { line = line, offset = offset + 5, verbosityLevel = full and 0 or nil })
		local result = quick and quick.displayString
		-- A broken probe (e.g. a name that isn't visible here) shows up as `{ [x: string]: any; }`.
		-- Only then pay for a diagnostics check, since Record<string, any> legitimately looks the same.
		if result and result:find("[x: string]: any", 1, true) then
			for _, d in ipairs(tsserver("semanticDiagnosticsSync", { includeLinePosition = true }) or {}) do
				local at = d.startLocation
				if at.line == line and at.offset >= offset and at.offset < offset + probe_len then
					return result, d.message
				end
			end
		end
		return result
	end)
	if full then
		set_limit(500)
	end
	tsserver("change", { line = line, offset = offset, endLine = line, endOffset = offset + probe_len, insertString = "" })

	if not ok or not text or problem or text:match("^type __Flat[^=]*= {}$") then
		local reason = problem or (not ok and tostring(text)) or "no type found"
		vim.notify(("TsFlatten: could not flatten `%s`: %s"):format(word, reason), vim.log.levels.WARN)
		return
	end

	return (comment or "") .. text:gsub("^type __Flat", "type " .. label:gsub("%%", "%%%%"))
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
