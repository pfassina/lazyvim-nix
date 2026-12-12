-- Marks Lua buffers so the e2e check can tell this file was loaded
vim.api.nvim_create_autocmd("FileType", {
  pattern = "lua",
  callback = function(ev)
    vim.b[ev.buf].e2e_user_autocmd = true
  end,
})
