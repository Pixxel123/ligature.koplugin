local CandidateRow = {}

local function slotText(index, candidates, personal_offer)
    if personal_offer then
        if index == 1 then
            return personal_offer.word
        elseif index == 2 then
            return personal_offer.added and "✓" or "+"
        end
        return " "
    end
    local candidate = candidates[index]
    return candidate and (candidate.output_word or candidate.word) or " "
end

CandidateRow.UNDO_LABEL = "↶ Undo"

-- The text each slot shows, in order. After a slide from backspace deletes
-- words, the row is three boxes with Undo alone in the middle one.
function CandidateRow.words(candidates, personal_offer, undo)
    if undo then
        return { " ", CandidateRow.UNDO_LABEL, " " }
    end
    local words = {}
    for index = 1, 4 do
        words[index] = slotText(index, candidates or {}, personal_offer)
    end
    return words
end

function CandidateRow:create(options)
    local undo = options.undo
    local handle = options.handle
    local horizontal_group = options.HorizontalGroup:new{
        allow_mirroring = false,
    }
    local layout = {}
    local keys = {}

    local words = CandidateRow.words(options.candidates,
        options.personal_offer, undo)
    local slot_count = #words
    local bold_index = undo and 2 or 1
    local gaps = slot_count - 1 + (handle and 1 or 0)
    local avail = options.width - 2 * options.padding
        - 2 * options.key_padding - gaps * options.key_padding
        - (handle and handle.width or 0)
    -- Each box as wide as its word and padding, as far as the row allows
    -- (candidate_widths.lua).
    local CandidateWidths = assert(options.CandidateWidths)
    local wants = {}
    for index, word in ipairs(words) do
        local natural = options.measure(word, index == bold_index)
        wants[index] = natural > 0 and natural + 2 * options.pad or 0
    end
    local widths = CandidateWidths.compute(wants, math.floor(avail))

    if handle and handle.side == "left" then
        table.insert(horizontal_group, handle.widget)
        table.insert(horizontal_group, options.horizontal_padding)
    end

    for index = 1, slot_count do
        local word = words[index]
        -- Marked while built, so that empty slots showing " " are not
        -- taken for the space bar.
        local virtual_key = options.VirtualKey:new{
            key = word,
            label = word,
            keyboard = options.keyboard,
            width = widths[index],
            height = options.height,
            is_swype_candidate = true,
            -- The top suggestion, or Undo, is bold.
            ligature_bold = index == bold_index or nil,
        }
        -- KOReader shrinks labels to fit with 2 px to spare; keep the
        -- row's own padding instead.
        options.fit_label(virtual_key, widths[index] - 2 * options.pad)
        virtual_key.swipe_callback = nil
        -- Holding a suggestion offers to block it; the lift that ends the
        -- hold must not also pick it.
        virtual_key.hold_callback = function()
            local offer = options.get_personal_offer
                and options.get_personal_offer()
            -- The dialog may take the lift instead, so it clears the flag
            -- again when it closes.
            if not offer and options.on_hold_candidate
                    and options.on_hold_candidate(index, function()
                        virtual_key.ignore_key_release = nil
                    end) then
                virtual_key.ignore_key_release = true
            end
        end
        virtual_key.callback = function()
            if undo then
                if index == 2 then
                    options.on_undo()
                end
                return
            end
            local offer = options.get_personal_offer
                and options.get_personal_offer()
            if offer then
                if index == 2 then
                    options.on_add_personal_word()
                end
            else
                options.on_select_candidate(index)
            end
        end
        table.insert(keys, virtual_key)
        table.insert(horizontal_group, virtual_key)
        table.insert(layout, virtual_key)
        if index ~= slot_count then
            table.insert(horizontal_group, options.horizontal_padding)
        end
    end

    if handle and handle.side == "right" then
        table.insert(horizontal_group, options.horizontal_padding)
        table.insert(horizontal_group, handle.widget)
    end

    return {
        widget = horizontal_group,
        layout = layout,
        keys = keys,
    }
end

return CandidateRow
