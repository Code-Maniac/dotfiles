-- None-ls sources: command line formatters and linters presented to Neovim as a
-- language server, so AstroLSP formats with them like any other server -
-- format on save, <Leader>lf and the toggles all come from astrolsp.lua.

-- shfmt is a system package (install.conf.yaml / install.docker.conf.yaml).
--
-- Style: shfmt ignores .editorconfig entirely once given any style flag, so the
-- defaults below are only passed when there is no .editorconfig to take the
-- style from.
local function shfmt_extra_args(params)
  local dir = vim.fs.dirname(params.bufname)
  if vim.fs.find(".editorconfig", { upward = true, path = dir })[1] then return {} end
  return { "-i", "4", "-ci" } -- 4-space indent, indent case branches
end

-- zsh support arrived in shfmt 3.11 (and is still experimental); older ones fail
-- on every zsh file. Checked once, the first time a zsh buffer is formatted.
local shfmt_zsh_ok
local function shfmt_supports_zsh()
  if shfmt_zsh_ok == nil then
    local out = vim.system({ "shfmt", "--version" }, { text = true }):wait().stdout or ""
    local major, minor = out:match "v?(%d+)%.(%d+)"
    major, minor = tonumber(major) or 0, tonumber(minor) or 0
    shfmt_zsh_ok = major > 3 or (major == 3 and minor >= 11)
  end
  return shfmt_zsh_ok
end

---@type LazySpec
return {
  "nvimtools/none-ls.nvim",
  opts = function(_, opts)
    local null_ls = require "null-ls"

    -- Only insert new sources, do not replace the existing ones
    opts.sources = require("astrocore").list_insert_unique(opts.sources, {
      -- the builtin only covers sh; -filename (which it passes) makes shfmt
      -- pick the bash/zsh dialect from the extension or shebang
      null_ls.builtins.formatting.shfmt.with {
        filetypes = { "sh", "bash", "zsh" },
        extra_args = shfmt_extra_args,
        runtime_condition = function(params) return params.ft ~= "zsh" or shfmt_supports_zsh() end,
      },
    })
  end,
}
