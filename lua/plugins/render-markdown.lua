return {
    'MeanderingProgrammer/render-markdown.nvim',
    dependencies = { 'nvim-treesitter/nvim-treesitter', 'nvim-mini/mini.nvim' },            -- if you use the mini.nvim suite
    -- dependencies = { 'nvim-treesitter/nvim-treesitter', 'nvim-mini/mini.icons' },        -- if you use standalone mini plugins
    -- dependencies = { 'nvim-treesitter/nvim-treesitter', 'nvim-tree/nvim-web-devicons' }, -- if you prefer nvim-web-devicons
    ---@module 'render-markdown'
    ---@type render.md.UserConfig
    opts = {
        -- Keep the cursor line rendered instead of showing raw markdown.
        -- Insert mode is not a render mode, so the whole buffer shows raw while typing.
        anti_conceal = { enabled = false },
        win_options = { concealcursor = { rendered = 'nvc' } },
        -- Floats (LSP hover, claude_explain) render in every mode
        overrides = { buftype = { nofile = {
            win_options = { concealcursor = { rendered = 'nvic' } },
        } } },
    },
}
