local M = {}

local function check_server(name, optional)
	local cfg = vim.lsp.config[name]
	local cmd = cfg and cfg.cmd
	if type(cmd) ~= "table" or type(cmd[1]) ~= "string" then
		vim.health.info(string.format("%s: dynamic or missing cmd", name))
		return
	end
	local bin = cmd[1]
	if vim.fn.executable(bin) == 1 then
		vim.health.ok(string.format("%s (%s)", name, bin))
	elseif optional then
		vim.health.info(string.format("%s: `%s` not found on PATH (optional)", name, bin))
	else
		vim.health.warn(string.format("%s: `%s` not found on PATH", name, bin))
	end
end

function M.check()
	local lsp = require("features.lsp")

	vim.health.start("LSP servers")
	for _, name in ipairs(lsp.servers or {}) do
		check_server(name, false)
	end
	for _, name in ipairs(lsp.optional_servers or {}) do
		check_server(name, true)
	end

	local ok, conform = pcall(require, "conform")
	if not ok then
		return
	end

	vim.health.start("Formatters")
	local seen, names = {}, {}
	for _, list in pairs(conform.formatters_by_ft or {}) do
		if type(list) == "table" then
			for _, item in ipairs(list) do
				if type(item) == "string" and not seen[item] then
					seen[item] = true
					table.insert(names, item)
				end
			end
		end
	end
	table.sort(names)
	for _, name in ipairs(names) do
		local info = conform.get_formatter_info(name)
		if info.available then
			vim.health.ok(string.format("%s (%s)", name, info.command))
		else
			vim.health.warn(string.format("%s: `%s` not found on PATH", name, info.command))
		end
	end
end

return M
