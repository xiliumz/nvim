return {
	plugins = { "auto-session" },
	setup = function()
		vim.o.sessionoptions = "blank,buffers,curdir,folds,help,tabpages,winsize,winpos,terminal,localoptions"
		require("auto-session").setup({
			auto_save = true,
			auto_restore = true,
			suppressed_dirs = { "~/", "~/Downloads", "/" },
		})
	end,
}
