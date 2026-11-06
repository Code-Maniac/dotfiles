-- Images from inside a docker container.
--
-- snacks.image normally hands kitty a file path to read (t=f), but kitty runs
-- on the host and the path only exists in the container, so nothing is drawn.
-- Sending the pixel data itself (t=d) is what snacks does for remote sessions;
-- SNACKS_SSH is its override for that environment, and only changes the
-- transfer mode. Terminal detection is unaffected: the query goes through the
-- host's tmux server, which the container shares via $TMUX.
--
-- Set from init, before snacks first reads its environment.

---@type LazySpec
return {
  "folke/snacks.nvim",
  init = function()
    if vim.uv.fs_stat "/.dockerenv" and not vim.env.SNACKS_SSH then vim.env.SNACKS_SSH = "1" end
  end,
}
