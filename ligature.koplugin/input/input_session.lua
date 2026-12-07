local InputSession = {}
InputSession.__index = InputSession

function InputSession:new()
    return setmetatable({
        candidates = nil,
        last_insert = nil,
        -- The most recently recognized swipe's signature. recordNoCandidate
        -- keeps it through clear(), so after a swipe with no candidate it
        -- is the only state left; backspace right after then clears it
        -- instead of deleting a character.
        failed_signature = nil,
        personal_offer = nil,
        completion = nil,
        -- The deletion a slide from backspace made, while the text box
        -- still holds it to undo: the box's undo_charlist at the time.
        -- No other box can hold the same table.
        undo = nil,
    }, self)
end

function InputSession:getCandidates()
    return self.candidates
end

-- Words completing the word being tapped out, shown in the suggestion
-- row. completion is what they were found for: { inputbox, prefix,
-- previous_word }. Nothing was inserted, so there is nothing to undo.
function InputSession:setCompletions(candidates, completion)
    self.candidates = candidates
    self.completion = completion
    self.last_insert = nil
    self.personal_offer = nil
    self.undo = nil
end

function InputSession:getCompletion()
    return self.completion
end

-- Drops the completions, if the row shows any; true when it did.
function InputSession:clearCompletions()
    if not self.completion then
        return false
    end
    self.completion = nil
    self.candidates = nil
    return true
end

-- Takes a candidate off the suggestions; returns the ones left.
function InputSession:removeCandidate(candidate)
    local remaining = {}
    for _, other in ipairs(self.candidates or {}) do
        if other ~= candidate and other.word ~= candidate.word then
            remaining[#remaining + 1] = other
        end
    end
    if self.candidates then
        self.candidates = remaining
    end
    return remaining
end

function InputSession:getLastInsert()
    return self.last_insert
end

function InputSession:getPersonalOffer()
    return self.personal_offer
end

function InputSession:setPersonalOffer(offer)
    self.personal_offer = offer
end

function InputSession:clearPersonalOffer()
    local had_offer = self.personal_offer ~= nil
    self.personal_offer = nil
    return had_offer
end

function InputSession:getUndo()
    return self.undo
end

function InputSession:setUndo(undo)
    self.undo = undo
end

-- Drops the undo, if there is one; true when it did.
function InputSession:clearUndo()
    local had_undo = self.undo ~= nil
    self.undo = nil
    return had_undo
end

function InputSession:hasCandidateState()
    return self.candidates ~= nil or self.failed_signature ~= nil
end

-- True when there is nothing for clear() to drop.
function InputSession:isClear()
    return self.candidates == nil and self.last_insert == nil
        and self.personal_offer == nil and self.completion == nil
        and self.failed_signature == nil and self.undo == nil
end

function InputSession:clear(keep_failed)
    self.candidates = nil
    self.last_insert = nil
    self.personal_offer = nil
    self.completion = nil
    self.undo = nil
    if not keep_failed then
        self.failed_signature = nil
    end
end

function InputSession:recordNoCandidate(signature)
    self.failed_signature = signature
    self:clear(true)
end

function InputSession:recordShortSignature(signature)
    self.failed_signature = signature
end

function InputSession:recordInsert(signature, candidates, previous_word,
        language)
    if not candidates or #candidates == 0 then
        return
    end
    local inserted = candidates[1].output_word or candidates[1].word
    self.candidates = candidates
    self.completion = nil
    self.personal_offer = nil
    self.undo = nil
    self.failed_signature = signature
    self.last_insert = {
        text = inserted,
        signature = signature,
        word = candidates[1].word,
        previous_word = previous_word,
        language = language,
    }
    return inserted
end

function InputSession:rejection()
    -- Completions typed nothing: backspace deletes as usual.
    if self.completion then
        return { handled = false }
    end
    if self.last_insert and self.last_insert.text then
        return {
            handled = true,
            text = self.last_insert.text,
            signature = self.last_insert.signature,
        }
    end
    if self:hasCandidateState() then
        return { handled = true }
    end
    return { handled = false }
end

function InputSession:selection(candidate)
    if not candidate or not self.last_insert then
        return
    end
    return {
        pending = self.last_insert,
        replacement = candidate.output_word or candidate.word,
        delete_text = self.last_insert.text,
    }
end

return InputSession
