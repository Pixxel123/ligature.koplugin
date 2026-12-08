local T = require("helper")
local it = T.it

local function newController(settings, clock, usage_model)
    local InputController = T.load("input_controller")
    local logger = { dbg = function() end, warn = function() end }
    local ui_manager = { scheduleIn = function() end }
    local context_model = { commit = function() end }
    settings = settings or {}
    return InputController:new(context_model, T.normalization, logger, {}, {},
        {}, ui_manager, {
            isTrue = function(_, name) return settings[name] == true end,
            nilOrTrue = function(_, name) return settings[name] ~= false end,
        }, nil, clock and {
            now = function() return clock.now end,
            ms = function(ms) return ms * 1000 end,
        }, usage_model)
end

local function newKeyboard(state)
    local key = {
        key = "a",
        dimen = { w = 100, h = 80 },
        onTapSelect = function() state.tapped = (state.tapped or 0) + 1 end,
    }
    return {
        swype_mvp_session = {
            recordShortSignature = function(_, signature)
                state.recorded = signature
            end,
        },
        _swypeKeyAt = function(_, pos)
            if pos then return "a", key end
        end,
        _swypeRefreshCandidateRow = function() end,
    }
end

it("types a one-letter trace as a tap once the finger lifts", function()
    local state = {}
    local handled = newController():finalizeSignature(newKeyboard(state), "a", {
        letter_points = { { x = 1, y = 1 } },
        released = true,
    })
    T.truthy(handled)
    T.eq(state.tapped, 1, "tapped")
    T.eq(state.recorded, nil, "no leftover swipe state")
end)

it("leaves a slide from a number key that crossed no other letter to KOReader",
        function()
    local state = {}
    local keyboard = newKeyboard(state)
    local number_key = {
        key = "5",
        onTapSelect = function() state.typed = "5" end,
    }
    -- The swipe counted as starting on "t", but its first point lies on
    -- a number key, which is no letter: a tap, or a flick for the key's
    -- alternate character, and KOReader knows which.
    keyboard._swypeKeyAt = function(_, pos)
        if pos then return nil, number_key end
    end
    local handled = newController():finalizeSignature(keyboard, "t", {
        letter_points = { { x = 1, y = 1 } },
        released = true,
    })
    T.eq(handled, false)
    T.eq(state.typed, nil, "typed by Ligature")
    T.eq(state.recorded, nil, "no leftover swipe state")
end)

it("recognizes a swipe as read shifted by the touch offset, and keeps "
        .. "where the finger went to learn from", function()
    local state = {}
    local keyboard = newKeyboard(state)
    local picked, kept
    keyboard.swype_mvp_session = {
        recordInsert = function() return "wed" end,
        getLastInsert = function() return {} end,
    }
    keyboard.inputbox = { addChars = function() end }
    function keyboard:_swypePickCandidates(signature, _, trace_info)
        picked = { signature = signature, trace_info = trace_info }
        return { { word = "wed" } }
    end
    function keyboard:_swypeTouchSample(trace_info)
        kept = trace_info
    end
    local controller = newController()
    controller.touch_model = {}
    controller.applyCandidateCase = function() end
    controller._takePendingSpace = function() end
    controller._gluedToPreviousWord = function() end
    controller._markPendingSpace = function() end
    controller.releaseOneShotShift = function() end
    local shifted = { points = {} }
    local trace_info = { points = {}, released = true,
        recognition = { signature = "wed", trace_info = shifted } }
    controller:finalizeSignature(keyboard, "qws", trace_info)
    T.eq(picked.signature, "wed")
    T.eq(picked.trace_info, shifted)
    T.eq(kept, trace_info, "the finger's own trace")
end)

it("ignores a one-letter trace finalized by the idle timer", function()
    local state = {}
    newController():finalizeSignature(newKeyboard(state), "a", {
        letter_points = { { x = 1, y = 1 } },
    })
    T.eq(state.tapped, nil, "not tapped")
    T.eq(state.recorded, "a", "recorded as before")
end)

-- Just enough of KOReader's InputText for typing at the cursor.
local function newInputBox()
    local box = { charlist = {}, charpos = 1 }
    function box:getChar(offset)
        return self.charlist[self.charpos + offset]
    end
    function box:addChars(chars)
        for char in chars:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            table.insert(self.charlist, self.charpos, char)
            self.charpos = self.charpos + 1
        end
    end
    function box:delChar()
        if self.charpos > 1 then
            table.remove(self.charlist, self.charpos - 1)
            self.charpos = self.charpos - 1
        end
    end
    function box:text()
        return table.concat(self.charlist)
    end
    return box
end

-- newInputBox that saves deletions the way KOReader's InputText does, for
-- its own undo.
local function newUndoInputBox(text)
    local box = newInputBox()
    local add, del = box.addChars, box.delChar
    function box:addChars(chars)
        add(self, chars)
        self.undo_charlist = nil
    end
    function box:delChar()
        local removed = self.charlist[self.charpos - 1]
        del(self)
        self.undo_charlist = { removed }
    end
    function box:delSelection(first, last)
        self.undo_charpos = self.charpos
        self.undo_charlist = {}
        for index = first, last do
            self.undo_charlist[#self.undo_charlist + 1] = self.charlist[index]
        end
        self.undo_startpos = first
        for index = last, first, -1 do
            table.remove(self.charlist, index)
        end
        self.charpos = first
    end
    function box:undoLastDeletion()
        for offset, char in ipairs(self.undo_charlist) do
            table.insert(self.charlist, self.undo_startpos + offset - 1, char)
        end
        self.charpos = self.undo_charpos
        self.undo_charlist = nil
    end
    box:addChars(text)
    return box
end

-- A two-letter trace starting at time start (microseconds), moving dx px.
local function slide(start, dx)
    local points = {
        { x = 90, y = 40, time = start },
        { x = 90 + dx, y = 40, time = start + 30000 },
    }
    return { letter_points = points, points = points, released = true }
end

local function tapThenSlide(gap_ms, dx, tapped_key)
    local clock = { now = 1000000 }
    local controller = newController(nil, clock)
    local state = {}
    local keyboard = newKeyboard(state)
    keyboard.inputbox = newInputBox()
    keyboard.inputbox.getText = keyboard.inputbox.text
    keyboard.swype_mvp_session = T.load("input_session"):new()
    keyboard._swypePickCandidates = function()
        state.picked = true
        return {}
    end
    controller:addChar(keyboard, tapped_key or "q")
    controller:finalizeSignature(keyboard, "ab",
        slide(clock.now + gap_ms * 1000, dx))
    return state
end

it("types a short slide right after a tap as a tap", function()
    local state = tapThenSlide(200, 40)
    T.eq(state.tapped, 1)
    T.eq(state.picked, nil)
end)

it("keeps a short slide long after a tap as a swipe", function()
    T.eq(tapThenSlide(900, 40).picked, true)
end)

it("keeps a swipe of a key's width right after a tap", function()
    T.eq(tapThenSlide(200, 100).picked, true)
end)

it("does not count a tapped space as tapping", function()
    T.eq(tapThenSlide(200, 40, " ").picked, true)
end)

local function newTypingKeyboard()
    local InputSession = T.load("input_session")
    return {
        inputbox = newInputBox(),
        swype_mvp_session = InputSession:new(),
        _swypeRefreshCandidateRow = function() end,
    }
end

local function typeKeys(controller, keyboard, ...)
    for _, key in ipairs({ ... }) do
        controller:addChar(keyboard, key)
    end
    return keyboard.inputbox:text()
end

local ON = { ligature_double_space_period = true }

it("turns two typed spaces after a word into a period", function()
    local controller = newController(ON)
    T.eq(typeKeys(controller, newTypingKeyboard(), "h", "i", " ", " ", "o"),
        "hi. o")
end)

it("turns a space after a swiped word into a period", function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    controller.applyCandidateCase = function() end
    controller:insertBestAndShowCandidates(keyboard, "hlo",
        { { word = "hello" }, { word = "hollow" } })
    T.eq(typeKeys(controller, keyboard, " "), "hello. ")
    -- Backspace must now remove one character, not the swiped "hello ".
    controller:delChar(keyboard)
    T.eq(keyboard.inputbox:text(), "hello.")
end)

it("keeps double spaces when the option is off", function()
    T.eq(typeKeys(newController(), newTypingKeyboard(), "h", "i", " ", " "),
        "hi  ")
end)

it("does not add a period after punctuation or a third space", function()
    local controller = newController(ON)
    T.eq(typeKeys(controller, newTypingKeyboard(), "h", "i", "!", " ", " "),
        "hi!  ")
    T.eq(typeKeys(controller, newTypingKeyboard(), "h", " ", " ", " "), "h.  ")
end)

it("does not add a period after the cursor moved or a backspace", function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "a", "b", " ")
    keyboard.inputbox.charpos = 2 -- cursor moved between a and b
    T.eq(typeKeys(controller, keyboard, " "), "a b ")

    keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "a", " ", "b")
    controller:delChar(keyboard)
    T.eq(typeKeys(controller, keyboard, " "), "a  ")
end)

it("leaves input method layouts alone", function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    keyboard.uwrap_func = function() end -- set by KOReader for IME layouts
    T.eq(typeKeys(controller, keyboard, "a", " ", " "), "a  ")
end)

it("works after non-Latin letters", function()
    local controller = newController(ON)
    T.eq(typeKeys(controller, newTypingKeyboard(), "д", "а", " ", " "), "да. ")
end)

local function swipe(controller, keyboard, ...)
    controller.applyCandidateCase = function() end
    local candidates = {}
    for index, word in ipairs({ ... }) do
        candidates[index] = { word = word }
    end
    controller:insertBestAndShowCandidates(keyboard, "x", candidates)
    return keyboard.inputbox:text()
end

it("puts the space before the next swiped word, not after", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    T.eq(swipe(controller, keyboard, "hello"), "hello")
    T.eq(swipe(controller, keyboard, "world"), "hello world")
end)

it("attaches punctuation to a swiped word", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    T.eq(typeKeys(controller, keyboard, ","), "hello,")
    T.eq(swipe(controller, keyboard, "world"), "hello, world")
end)

it("starts a new word when a letter is tapped after a swipe", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    T.eq(typeKeys(controller, keyboard, "a"), "hello a")
end)

it("spaces a swipe after a tapped one-letter word", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "i")
    T.eq(swipe(controller, keyboard, "cannot"), "i cannot")
end)

it("spaces a swipe after a stray character used up the pending space",
        function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "has")
    typeKeys(controller, keyboard, "%")
    controller:delChar(keyboard)
    T.eq(swipe(controller, keyboard, "the"), "has the")
end)

it("does not space a swipe at the start of a field", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    T.eq(swipe(controller, keyboard, "hello"), "hello")
end)

it("does not space a swipe after a typed space", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "a", " ")
    T.eq(swipe(controller, keyboard, "hello"), "a hello")
end)

it("does not space a swipe after unspaced punctuation", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "(")
    T.eq(swipe(controller, keyboard, "hello"), "(hello")
end)

it("does not space a swipe with the cursor inside a word", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    typeKeys(controller, keyboard, "h", "e", "l", "l", "o")
    keyboard.inputbox.charpos = 4 -- between "hel" and "lo"
    T.eq(swipe(controller, keyboard, "x"), "helxlo")
end)

it("types one space when space is tapped after a swipe", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    T.eq(typeKeys(controller, keyboard, " "), "hello ")
    T.eq(swipe(controller, keyboard, "world"), "hello world")
end)

it("forgets the pending space once the cursor moves", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    keyboard.inputbox.charpos = 1
    T.eq(typeKeys(controller, keyboard, "a"), "ahello")
end)

it("removes a swiped word with one backspace", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    keyboard._swypeReset = function() end
    swipe(controller, keyboard, "hi")
    swipe(controller, keyboard, "hello")
    controller:delChar(keyboard)
    T.eq(keyboard.inputbox:text(), "hi ")
    T.eq(swipe(controller, keyboard, "there"), "hi there")
end)

it("keeps the pending space when a suggestion is picked", function()
    local controller = newController()
    controller.context_model.learn = function() end
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello", "hollow")
    controller:selectCandidate(keyboard, { word = "hollow" })
    T.eq(keyboard.inputbox:text(), "hollow")
    T.eq(swipe(controller, keyboard, "world"), "hollow world")
end)

it("does not add a period after punctuation typed after a swipe",
        function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    T.eq(typeKeys(controller, keyboard, ",", " "), "hello, ")
end)

it("clears the suggestions when a space after a swipe becomes a period",
        function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    local refreshed = 0
    keyboard._swypeRefreshCandidateRow = function()
        refreshed = refreshed + 1
    end
    swipe(controller, keyboard, "hello", "help")
    refreshed = 0
    T.eq(typeKeys(controller, keyboard, " "), "hello. ")
    T.eq(keyboard.swype_mvp_session:getCandidates(), nil)
    T.truthy(refreshed > 0, "suggestion row redrawn")
end)

it("keeps a pending space to the text field it belongs to", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello")
    -- Another field of the same dialog, its cursor at the same position.
    keyboard.inputbox = newInputBox()
    keyboard.inputbox:addChars("abcde")
    T.eq(typeKeys(controller, keyboard, "w"), "abcdew")
end)

-- A text box and keyboard around a real input session, for blocking.
local function blockingSetup(usage_model)
    local InputController = T.load("input_controller")
    local blocked, unblocked = {}, {}
    local blocked_words = {
        add = function(_, language, word)
            table.insert(blocked, language .. ":" .. word)
            return true
        end,
        remove = function(_, language, word)
            table.insert(unblocked, language .. ":" .. word)
            return true
        end,
    }
    local personal = {
        add = function() return true end,
    }
    local controller = InputController:new(
        { learn = function() end, commit = function() end },
        T.normalization, { dbg = function() end, warn = function() end }, {},
        personal, {}, { scheduleIn = function() end },
        { isTrue = function() return false end }, blocked_words, nil,
        usage_model)
    local inputbox = { text = "" }
    function inputbox:addChars(chars)
        self.text = self.text .. chars
        self.charpos = #self.text + 1
    end
    function inputbox:delChar()
        self.text = self.text:sub(1, -2)
        self.charpos = #self.text + 1
    end
    function inputbox:getText() return self.text end
    local keyboard = {
        inputbox = inputbox,
        swype_mvp_dictionary = "en",
        swype_mvp_session = T.load("input_session"):new(),
        _swypeReset = function() end,
        _swypeRefreshCandidateRow = function() end,
    }
    local candidates = { { word = "was" }, { word = "wax" } }
    inputbox:addChars(keyboard.swype_mvp_session:recordInsert(
        "wqas", candidates, nil))
    return controller, keyboard, candidates, blocked, unblocked
end

it("replaces the swiped word with the next suggestion when blocked",
        function()
    local controller, keyboard, candidates, blocked = blockingSetup()
    T.eq(keyboard.inputbox.text, "was")
    T.truthy(controller:blockCandidate(keyboard, candidates[1]))
    T.eq(blocked[1], "en:was")
    T.eq(keyboard.inputbox.text, "wax")
end)

it("drops a blocked suggestion from the row", function()
    local controller, keyboard, candidates, blocked = blockingSetup()
    T.truthy(controller:blockCandidate(keyboard, candidates[2]))
    T.eq(blocked[1], "en:wax")
    T.eq(keyboard.inputbox.text, "was", "typed word kept")
    local shown = keyboard.swype_mvp_session:getCandidates()
    T.eq(#shown, 1)
    T.eq(shown[1].word, "was")
end)

it("unblocks a word added to personal words", function()
    local controller, keyboard, _, _, unblocked = blockingSetup()
    keyboard.swype_mvp_session:setPersonalOffer({ word = "bq" })
    T.truthy(controller:addPersonalWord(keyboard))
    T.eq(unblocked[1], "en:bq")
end)

-- A real usage model over settings held in memory.
local function newUsageModel()
    local values = {}
    local settings = {
        readSetting = function(_, key, default)
            if values[key] == nil then return default end
            return values[key]
        end,
        saveSetting = function(_, key, value) values[key] = value end,
    }
    return T.load("usage_model"):new(settings, "usage"), values
end

-- A controller that counts kept words, a keyboard to type them on, and the
-- model.
local function usageSetup()
    local model, values = newUsageModel()
    local controller = newController(nil, nil, model)
    controller.context_model.learn = function() end
    local keyboard = newTypingKeyboard()
    keyboard._swypeReset = function() end
    return controller, keyboard, model, values
end

it("counts a swiped word once it is left in the text", function()
    local controller, keyboard, model = usageSetup()
    swipe(controller, keyboard, "hello", "hollow")
    T.eq(model:uses("hello"), 0, "not until it is kept")
    controller:commitPendingContext(keyboard)
    controller:commitPendingContext(keyboard)
    T.eq(model:uses("hello"), 1)
    T.eq(model:uses("hollow"), 0)
end)

it("counts a picked word twice, and only that word", function()
    local controller, keyboard, model = usageSetup()
    swipe(controller, keyboard, "hello", "hollow")
    controller:selectCandidate(keyboard, { word = "hollow" })
    T.eq(model:uses("hollow"), 2)
    T.eq(model:uses("hello"), 0, "the first choice was replaced")
    controller:commitPendingContext(keyboard)
    T.eq(model:uses("hollow"), 2, "the pick is not counted again")
end)

it("counts nothing for a swiped word that is deleted again", function()
    local controller, keyboard, model = usageSetup()
    swipe(controller, keyboard, "hello")
    controller:delChar(keyboard)
    controller:commitPendingContext(keyboard)
    T.eq(model:uses("hello"), 0)
end)

it("counts a word swiped after a deleted one as a new word", function()
    local controller, keyboard, model = usageSetup()
    swipe(controller, keyboard, "hello")
    controller:delChar(keyboard)
    swipe(controller, keyboard, "hollow")
    controller:commitPendingContext(keyboard)
    T.eq(model:uses("hello"), 0)
    T.eq(model:uses("hollow"), 1)
end)

it("counts the suggestion that replaces a blocked word once", function()
    local model = newUsageModel()
    local controller, keyboard, candidates = blockingSetup(model)
    T.truthy(controller:blockCandidate(keyboard, candidates[1]))
    T.eq(model:uses("wax"), 1, "the user did not choose it")
    T.eq(model:uses("was"), 0)
end)

it("tells recognition how often a word was kept", function()
    local controller, _, model = usageSetup()
    T.eq(controller:wordUses("water"), 0)
    model:learn("water", 3)
    T.eq(controller:wordUses("water"), 3)
    T.eq(newController():wordUses("water"), 0, "with no model")
end)

it("saves the counts along with the word pairs", function()
    local controller, _, model, values = usageSetup()
    local pairs_saved = 0
    controller.context_model.save = function() pairs_saved = pairs_saved + 1 end
    model:learn("water")
    controller:saveContext()
    T.eq(pairs_saved, 1)
    T.eq(values.usage.water, 1)
end)

it("keeps learning words optional", function()
    local controller = newController()
    controller.context_model.learn = function() end
    local keyboard = newTypingKeyboard()
    swipe(controller, keyboard, "hello", "hollow")
    controller:selectCandidate(keyboard, { word = "hollow" })
    controller:commitPendingContext(keyboard)
    controller.context_model.save = function() end
    controller:saveContext()
    T.eq(keyboard.inputbox:text(), "hollow")
end)

-- A controller learning word pairs in a real model over settings held in
-- memory, and a keyboard typing in language.
local function pairsSetup(language)
    local controller = newController()
    local values = {}
    controller.context_model = T.load("context_model"):new({
        readSetting = function(_, key, default)
            if values[key] == nil then return default end
            return values[key]
        end,
        saveSetting = function(_, key, value) values[key] = value end,
    }, "pairs")
    controller.applyCandidateCase = function() end
    local keyboard = newTypingKeyboard()
    keyboard.swype_mvp_dictionary = language
    return controller, keyboard, controller.context_model
end

it("learns a kept swipe in the language it was swiped in", function()
    local controller, keyboard, model = pairsSetup("pl")
    controller:insertBestAndShowCandidates(keyboard, "x",
        { { word = "dzien" } }, "dobry")
    keyboard.swype_mvp_dictionary = "en"
    controller:commitPendingContext(keyboard)
    T.eq(model:bonus("dobry", "dzien", 0, "pl"), 600)
    T.eq(model:bonus("dobry", "dzien", 0, "en"), 0)
end)

it("learns a picked suggestion in the language it was swiped in",
        function()
    local controller, keyboard, model = pairsSetup("pl")
    controller:insertBestAndShowCandidates(keyboard, "x",
        { { word = "dzien" }, { word = "dzieki" } }, "dobry")
    controller:selectCandidate(keyboard, { word = "dzieki" })
    T.eq(model:bonus("dobry", "dzieki", 0, "pl"), 600)
    T.eq(model:bonus("dobry", "dzieki", 0, "en"), 0)
    T.eq(model:bonus("dobry", "dzien", 0, "pl"), 0, "the replaced word")
end)

it("gives a swipe the pairs learned in the keyboard's language", function()
    local controller, _, model = pairsSetup("pl")
    controller.dictionary_store = { pairBonus = function() return 0 end }
    model:learn("dobry", "dzien", "pl")
    T.eq(controller:contextBonus("dobry", "dzien", "pl"), 600)
    T.eq(controller:contextBonus("dobry", "dzien", "en"), 0)
end)

-- A controller with a touch offset model that records what it is taught,
-- and a keyboard whose swipes carry a touch sample.
local function touchSetup()
    local taught = {}
    local controller = newController()
    controller.context_model.learn = function() end
    -- Whole words, as the plugin's normalization spells them on the keys.
    controller.normalization = setmetatable({
        normalizeText = function(_, text) return (text:gsub("%A", "")) end,
    }, { __index = T.normalization })
    controller.touch_model = {
        learnSample = function(_, sample, letters, weight)
            taught[#taught + 1] = { sample = sample, letters = letters,
                weight = weight }
        end,
    }
    local keyboard = newTypingKeyboard()
    keyboard._swypeReset = function() end
    local sample = { mode = "one-handed" }
    function keyboard:_swypeTouchSample(trace_info)
        return trace_info and trace_info.touch_sample
    end
    local function swipeTraced(...)
        controller.applyCandidateCase = function() end
        local candidates = {}
        for index, word in ipairs({ ... }) do
            candidates[index] = { word = word }
        end
        controller:insertBestAndShowCandidates(keyboard, "x", candidates,
            nil, { touch_sample = sample })
    end
    return controller, keyboard, taught, sample, swipeTraced
end

it("learns where the finger landed from a swiped word once it is kept",
        function()
    local controller, keyboard, taught, sample, swipeTraced = touchSetup()
    swipeTraced("Hello", "hollow")
    T.eq(#taught, 0, "not until it is kept")
    controller:commitPendingContext(keyboard)
    controller:commitPendingContext(keyboard)
    T.eq(#taught, 1)
    T.eq(taught[1].sample, sample)
    T.eq(taught[1].letters, "hello", "the word as the keys spell it")
    T.eq(taught[1].weight, 1)
end)

it("learns where the finger landed from a picked word, twice over, and "
        .. "only once", function()
    local controller, keyboard, taught, _, swipeTraced = touchSetup()
    swipeTraced("hello", "hollow")
    controller:selectCandidate(keyboard, { word = "hollow" })
    controller:commitPendingContext(keyboard)
    T.eq(#taught, 1)
    T.eq(taught[1].letters, "hollow")
    T.eq(taught[1].weight, 2)
end)

it("learns nothing about touch from the word put in for a blocked one",
        function()
    local controller, keyboard, taught, _, swipeTraced = touchSetup()
    controller.blocked_words = { add = function() return true end }
    swipeTraced("hello", "hollow")
    T.truthy(controller:blockCandidate(keyboard, { word = "hello" }))
    controller:commitPendingContext(keyboard)
    T.eq(#taught, 0, "the user never chose hollow")
end)

it("learns nothing about touch from a swiped word deleted again", function()
    local controller, keyboard, taught, _, swipeTraced = touchSetup()
    swipeTraced("hello")
    controller:delChar(keyboard)
    controller:commitPendingContext(keyboard)
    T.eq(#taught, 0)
end)

it("deletes the words a slide from backspace picked in one step",
        function()
    local InputSession = T.load("input_session")
    local session = InputSession:new()
    local box = { charlist = {}, charpos = 1 }
    for char in ("one two three"):gmatch(".") do
        box.charlist[#box.charlist + 1] = char
    end
    box.charpos = #box.charlist + 1
    local selections = 0
    function box:delSelection(first, last)
        selections = selections + 1
        for index = last, first, -1 do
            table.remove(self.charlist, index)
        end
        self.charpos = first
    end
    local refreshed = 0
    local keyboard = {
        inputbox = box,
        swype_mvp_session = session,
        swype_mvp_tapped_word = { inputbox = box, charpos = 14 },
        _swypeReset = function() end,
        _swypeRefreshCandidateRow = function()
            refreshed = refreshed + 1
        end,
    }
    session.last_insert = { word = "three", text = "three" }
    newController():deleteBefore(keyboard, 5)
    T.eq(table.concat(box.charlist), "one ")
    T.eq(box.charpos, 5)
    T.eq(selections, 1, "one step")
    T.eq(session.last_insert, nil, "backspace no longer undoes a swipe")
    T.eq(keyboard.swype_mvp_tapped_word, nil)
    T.truthy(refreshed >= 1, "suggestion row cleared")
end)

-- A slide from backspace deleted "two three" from "one two three".
local function undoSetup()
    local controller = newController()
    local state = { refreshed = 0, scheduled = 0 }
    controller.ui_manager.scheduleIn = function()
        state.scheduled = state.scheduled + 1
    end
    local box = newUndoInputBox("one two three")
    local keyboard = newTypingKeyboard()
    keyboard.inputbox = box
    keyboard._swypeReset = function() end
    keyboard._swypeRefreshCandidateRow = function()
        state.refreshed = state.refreshed + 1
    end
    controller:deleteBefore(keyboard, 5)
    return controller, keyboard, box, keyboard.swype_mvp_session, state
end

it("offers undo after a slide deletes words", function()
    local _, _, box, session, state = undoSetup()
    T.eq(box:text(), "one ")
    T.eq(session:getUndo(), box.undo_charlist)
    T.eq(state.refreshed, 1, "one row refresh a slide")
end)

it("puts the words and the cursor back on undo", function()
    local controller, keyboard, box, session = undoSetup()
    T.eq(controller:undoDelete(keyboard), true)
    T.eq(box:text(), "one two three")
    T.eq(box.charpos, 14)
    T.eq(session:getUndo(), nil)
end)

it("offers no undo in a text box that saves no deletion", function()
    local box = newInputBox()
    box:addChars("one two three")
    function box:delSelection(first, last)
        for index = last, first, -1 do
            table.remove(self.charlist, index)
        end
        self.charpos = first
    end
    local keyboard = newTypingKeyboard()
    keyboard.inputbox = box
    keyboard._swypeReset = function() end
    newController():deleteBefore(keyboard, 5)
    T.eq(box:text(), "one ")
    T.eq(keyboard.swype_mvp_session:getUndo(), nil)
end)

it("offers no undo when the slide saved no new deletion", function()
    local box = newUndoInputBox("one two three")
    box.undo_charlist = { "old" }
    function box:delSelection(first, last)
        for index = last, first, -1 do
            table.remove(self.charlist, index)
        end
        self.charpos = first
    end
    local keyboard = newTypingKeyboard()
    keyboard.inputbox = box
    keyboard._swypeReset = function() end
    newController():deleteBefore(keyboard, 5)
    T.eq(box:text(), "one ")
    T.eq(keyboard.swype_mvp_session:getUndo(), nil)
end)

it("starts no add-word offer while undo is shown", function()
    local _, _, _, _, state = undoSetup()
    T.eq(state.scheduled, 0)
end)

it("drops undo when a letter is typed", function()
    local controller, keyboard, box, session = undoSetup()
    controller:addChar(keyboard, "x")
    T.eq(session:getUndo(), nil)
    T.eq(controller:undoDelete(keyboard), false)
    T.eq(box:text(), "one x")
end)

it("drops undo on backspace", function()
    local controller, keyboard, box, session = undoSetup()
    controller:delChar(keyboard)
    T.eq(session:getUndo(), nil)
    T.eq(controller:undoDelete(keyboard), false)
    T.eq(box:text(), "one")
end)

it("drops undo when the cursor moves", function()
    local controller, keyboard, _, session, state = undoSetup()
    controller:cursorMoved(keyboard)
    T.eq(session:getUndo(), nil)
    T.eq(state.refreshed, 2)
end)

it("leaves a deletion made elsewhere alone", function()
    local controller, keyboard, box = undoSetup()
    box:delSelection(1, 2)
    T.eq(controller:undoDelete(keyboard), false)
    T.eq(box:text(), "e ")
end)

it("redraws the row once when it drops an undo", function()
    local controller, keyboard, _, session, state = undoSetup()
    controller:dropUndo(keyboard)
    controller:dropUndo(keyboard)
    T.eq(session:getUndo(), nil)
    T.eq(state.refreshed, 2, "1 slide + 1 drop")
end)

-- Some plugins give the keyboard their own input box rather than
-- KOReader's InputText. Ink-Away's (ink/view/textedit.lua) has only the
-- methods KOReader's own keyboard calls, and no getChar, getText,
-- delSelection, charpos or charlist. It crashed KOReader on the space
-- after a swiped word, calling the missing getChar.
local function newInkAwayInputBox()
    local text = {}
    local view = {}
    function view:textAddChars(s)
        for char in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
            text[#text + 1] = char
        end
    end
    function view:textDelChar()
        text[#text] = nil
    end
    local inputbox = {
        parent = view,
        addChars = function(_, s) view:textAddChars(s) end,
        delChar = function() view:textDelChar() end,
        delWord = function() view:textDelChar() end,
        delToStartOfLine = function() end,
        leftChar = function() end,
        rightChar = function() end,
        upLine = function() end,
        downLine = function() end,
        goToStartOfLine = function() end,
        goToEndOfLine = function() end,
        scrollUp = function() end,
        scrollDown = function() end,
    }
    return inputbox, function() return table.concat(text) end
end

it("types, swipes and deletes in an input box like Ink-Away's", function()
    local controller = newController(ON)
    local keyboard = newTypingKeyboard()
    local box, text = newInkAwayInputBox()
    keyboard.inputbox = box
    keyboard._swypeReset = function() end
    controller.context_model.learn = function() end
    controller.applyCandidateCase = function() end
    local function swipeWords(...)
        local candidates = {}
        for index, word in ipairs({ ... }) do
            candidates[index] = { word = word }
        end
        controller:insertBestAndShowCandidates(keyboard, "x", candidates)
    end

    for _, key in ipairs({ "M", "a", "l", "a", "z", "a", "n", " " }) do
        controller:addChar(keyboard, key)
    end
    swipeWords("book", "nook")
    T.eq(text(), "Malazan book")
    -- The tap that crashed KOReader: space after a swiped word. Without
    -- getChar there is no telling the word before, so no period.
    controller:addChar(keyboard, " ")
    controller:addChar(keyboard, " ")
    T.eq(text(), "Malazan book  ")
    swipeWords("of", "if")
    T.eq(text(), "Malazan book  of")
    -- Backspace right after a swipe takes the whole word back.
    controller:delChar(keyboard)
    T.eq(text(), "Malazan book  ")
    swipeWords("the", "they")
    controller:selectCandidate(keyboard, keyboard.swype_mvp_session
        .candidates[2])
    T.eq(text(), "Malazan book  they")
    controller:addChar(keyboard, ".")
    T.eq(text(), "Malazan book  they.")
end)

it("deletes back with delChar in an input box without delSelection",
        function()
    local box = newInputBox()
    box.delSelection = nil
    box:addChars("one three")
    local keyboard = {
        inputbox = box,
        swype_mvp_session = T.load("input_session"):new(),
        _swypeReset = function() end,
        _swypeRefreshCandidateRow = function() end,
    }
    newController():deleteBefore(keyboard, 5)
    T.eq(box:text(), "one ")
    T.eq(box.charpos, 5)
end)

-- Moving the cursor with the keyboard's arrow keys, or a slide along
-- space, ends what was tied to where it was.
local function newMovingInputBox()
    local box = newInputBox()
    function box:leftChar()
        if self.charpos > 1 then self.charpos = self.charpos - 1 end
    end
    return box
end

it("keeps a swiped word once the cursor moves off it", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    keyboard.inputbox = newMovingInputBox()
    keyboard._swypeReset = function() end
    controller.context_model.learn = function() end
    swipe(controller, keyboard, "hello", "hallo")
    keyboard.inputbox:leftChar()
    keyboard.inputbox:leftChar()
    controller:cursorMoved(keyboard)
    -- Backspace deletes one character, not the swiped word's length of
    -- text before the new cursor.
    controller:delChar(keyboard)
    T.eq(keyboard.inputbox:text(), "helo")
    T.eq(keyboard.swype_mvp_session:getCandidates(), nil, "suggestions gone")
end)

it("drops the waiting space when the cursor moves, even in an input box "
        .. "without charpos", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    local box, text = newInkAwayInputBox()
    keyboard.inputbox = box
    keyboard._swypeReset = function() end
    controller.applyCandidateCase = function() end
    controller:insertBestAndShowCandidates(keyboard, "x", { { word = "book" } })
    controller:cursorMoved(keyboard)
    -- The space was for the place the swipe ended, which the cursor left.
    controller:addChar(keyboard, "s")
    T.eq(text(), "books")
end)

it("leaves the suggestion row alone on a cursor move with nothing to drop",
        function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    local refreshed = 0
    keyboard._swypeRefreshCandidateRow = function()
        refreshed = refreshed + 1
    end
    controller:cursorMoved(keyboard)
    controller:cursorMoved(keyboard)
    T.eq(refreshed, 0)
end)

-- KOReader's own backspace flick and hold delete through the text box,
-- not through the controller.
it("stops backspace taking a swiped word back once KOReader's own "
        .. "backspace gestures delete text", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    keyboard._swypeReset = function() end
    local learned = 0
    controller.context_model.learn = function() learned = learned + 1 end
    keyboard.inputbox:addChars("one two ")
    swipe(controller, keyboard, "three", "there")
    -- The flick: the text box deletes the swiped word itself.
    for _ = 1, 5 do
        keyboard.inputbox:delChar()
    end
    controller:textDeleted(keyboard)
    -- Backspace deletes one character, not the swiped word's length.
    controller:delChar(keyboard)
    T.eq(keyboard.inputbox:text(), "one two")
    T.eq(keyboard.swype_mvp_session:getCandidates(), nil, "suggestions gone")
    T.eq(learned, 0, "a deleted word's pair is not learned")
end)

it("drops undo when KOReader's own backspace gestures delete text",
        function()
    local controller, keyboard, _, session, state = undoSetup()
    controller:textDeleted(keyboard)
    T.eq(session:getUndo(), nil)
    T.eq(state.refreshed, 2, "1 slide + 1 drop")
end)

it("leaves the suggestion row alone when KOReader's own backspace "
        .. "gestures delete text with nothing to drop", function()
    local controller = newController()
    local keyboard = newTypingKeyboard()
    local refreshed = 0
    keyboard._swypeRefreshCandidateRow = function()
        refreshed = refreshed + 1
    end
    controller:textDeleted(keyboard)
    T.eq(refreshed, 0)
end)
