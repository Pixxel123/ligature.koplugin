local T = require("helper")
local it = T.it

local function create(on_hold_candidate)
    local built = {}
    local VirtualKey = {}
    function VirtualKey:new(options)
        -- What the key sees while it is being built.
        built[#built + 1] = { is_swype_candidate = options.is_swype_candidate }
        return options
    end
    local horizontal_padding = {}
    local row = T.load("candidate_row"):create{
        HorizontalGroup = { new = function() return {} end },
        VirtualKey = VirtualKey,
        CandidateWidths = T.load("candidate_widths"),
        width = 400, height = 40, key_padding = 2, padding = 2,
        horizontal_padding = horizontal_padding,
        candidates = {},
        measure = function() return 0 end,
        pad = 0,
        fit_label = function() end,
        on_select_candidate = function() end,
        on_hold_candidate = on_hold_candidate,
    }
    return row, built, horizontal_padding
end

it("marks slots as suggestions while they are built", function()
    local _, built = create()
    T.eq(#built, 4)
    for _, key in ipairs(built) do
        T.eq(key.is_swype_candidate, true)
    end
end)

it("lets a slot take taps again once the block dialog closes", function()
    local done
    local row = create(function(_, close)
        done = close
        return true
    end)
    local slot = row.keys[2]
    slot.hold_callback()
    T.eq(slot.ignore_key_release, true, "the lift ending the hold is ignored")
    -- The dialog took the lift; closing it must not leave the flag behind.
    done()
    T.eq(slot.ignore_key_release, nil)
end)

it("keeps the key gap between slots", function()
    local row, _, horizontal_padding = create()
    T.eq(row.layout[1].width, 97)
    T.eq(row.widget[2], horizontal_padding)
end)

local function createWithHandle(handle)
    local built = {}
    local VirtualKey = {}
    function VirtualKey:new(options)
        built[#built + 1] = { ligature_bold = options.ligature_bold }
        return options
    end
    local gap = { gap = true }
    local row = T.load("candidate_row"):create{
        HorizontalGroup = { new = function() return {} end },
        VirtualKey = VirtualKey,
        CandidateWidths = T.load("candidate_widths"),
        width = 400, height = 40, key_padding = 2, padding = 2,
        horizontal_padding = gap,
        candidates = {},
        measure = function() return 0 end,
        pad = 0,
        fit_label = function() end,
        on_select_candidate = function() end,
        handle = handle,
    }
    return row, built
end

it("bolds only the top suggestion", function()
    local _, built = createWithHandle()
    T.eq(built[1].ligature_bold, true)
    T.eq(built[2].ligature_bold, nil)
    T.eq(built[3].ligature_bold, nil)
    T.eq(built[4].ligature_bold, nil)
end)

it("puts a left handle first, then a gap, and narrows the slots",
        function()
    local row = createWithHandle{
        widget = { handle = true }, width = 40, side = "left",
    }
    T.eq(row.widget[1].handle, true)
    T.eq(row.widget[2].gap, true)
    T.eq(row.layout[1].width, 86)
end)

it("puts a right handle last, after a gap", function()
    local row = createWithHandle{
        widget = { handle = true }, width = 40, side = "right",
    }
    T.eq(row.widget[#row.widget].handle, true)
    T.eq(row.widget[#row.widget - 1].gap, true)
end)

-- A row built with words measured at 10 px a letter and 5 px padding.
local function createSized(candidates, fitted)
    local VirtualKey = {}
    function VirtualKey:new(options) return options end
    return T.load("candidate_row"):create{
        HorizontalGroup = { new = function() return {} end },
        VirtualKey = VirtualKey,
        CandidateWidths = T.load("candidate_widths"),
        width = 424, height = 40, key_padding = 2, padding = 2,
        horizontal_padding = {},
        candidates = candidates,
        on_select_candidate = function() end,
        measure = function(word) return word == " " and 0 or #word * 10 end,
        pad = 5,
        fit_label = function(key, max_width)
            fitted[#fitted + 1] = { key.label, max_width }
        end,
    }
end

it("sizes each box to its word", function()
    local fitted = {}
    local row = createSized({ { word = "international" }, { word = "in" },
        { word = "it" }, { word = "is" } }, fitted)
    -- Four boxes share 424 - 2*2 - 2*2 - 3*2 = 410 px.
    local total = 0
    for _, key in ipairs(row.keys) do total = total + key.width end
    T.eq(total, 410)
    T.truthy(row.keys[1].width > row.keys[2].width, "long word wider")
    T.eq(row.keys[2].width, row.keys[3].width, "short words alike")
    T.eq(fitted[1][1], "international")
    T.eq(fitted[1][2], row.keys[1].width - 10, "inside the padding")
end)

it("lists the words the row shows", function()
    local words = T.load("candidate_row").words(
        { { word = "one" }, { word = "two" } }, nil)
    T.eq(table.concat(words, "|"), "one|two| | ")
    local offer = T.load("candidate_row").words({}, { word = "zyx" })
    T.eq(table.concat(offer, "|"), "zyx|+| | ")
end)

-- The row as it is while the session holds an undo.
local function createUndo(on_undo, on_select, measure)
    local VirtualKey = {}
    function VirtualKey:new(options) return options end
    return T.load("candidate_row"):create{
        HorizontalGroup = { new = function() return {} end },
        VirtualKey = VirtualKey,
        CandidateWidths = T.load("candidate_widths"),
        width = 424, height = 40, key_padding = 2, padding = 2,
        horizontal_padding = {},
        candidates = {},
        undo = true,
        on_undo = on_undo,
        measure = measure or function() return 0 end,
        pad = 0,
        fit_label = function() end,
        on_select_candidate = on_select,
    }
end

it("shows Undo alone in the middle box of three", function()
    local row = createUndo()
    T.eq(#row.keys, 3)
    T.eq(row.keys[1].label, " ")
    T.eq(row.keys[3].label, " ")
    T.eq(row.keys[2].label, T.load("candidate_row").UNDO_LABEL)
end)

it("makes the Undo box the bold one", function()
    local row = createUndo()
    T.eq(row.keys[2].ligature_bold, true)
    T.eq(row.keys[1].ligature_bold, nil)
end)

it("undoes on a tap in the middle box only", function()
    local undone, selected = 0, 0
    local row = createUndo(function() undone = undone + 1 end,
        function() selected = selected + 1 end)
    row.keys[1].callback()
    row.keys[3].callback()
    T.eq(undone, 0)
    T.eq(selected, 0)
    row.keys[2].callback()
    T.eq(undone, 1)
    T.eq(selected, 0)
end)

it("keeps the row as wide with three boxes as with four", function()
    local function measure(word) return word == " " and 0 or #word * 10 end
    local w3, w4 = {}, {}
    for index, key in ipairs(createUndo(nil, nil, measure).keys) do
        w3[index] = key.width
    end
    local row = createSized({ { word = "one" } }, {})
    for index, key in ipairs(row.keys) do w4[index] = key.width end
    T.eq(#w4, 4)
    -- Widths plus key gaps: the adapter swaps rows in place.
    T.eq(w3[1] + w3[2] + w3[3] + 2 * 2,
        w4[1] + w4[2] + w4[3] + w4[4] + 3 * 2)
end)
