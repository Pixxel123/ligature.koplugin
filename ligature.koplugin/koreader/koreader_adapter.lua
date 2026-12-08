local KoreaderAdapter = {}
KoreaderAdapter.__index = KoreaderAdapter

function KoreaderAdapter:new(options)
    return setmetatable(options, self)
end

function KoreaderAdapter:install(VirtualKeyboard)
    if VirtualKeyboard._ligature_adapter_installed then
        return VirtualKeyboard
    end
    VirtualKeyboard._ligature_adapter_installed = true

    local original_init = assert(VirtualKeyboard.init)
    local original_show = assert(VirtualKeyboard.onShow)
    local original_close_widget = assert(VirtualKeyboard.onCloseWidget)
    local original_refresh = assert(VirtualKeyboard._refresh)
    local adapter = self

    -- The hatched strips are drawn over the page at 40% (as ZenOS does),
    -- so repainting the keyboard alone would stamp the hatch on its last
    -- copy and darken it. With strips showing, every window is
    -- repainted, page first, but only the keyboard's band is refreshed.
    -- Read the keys' place once they have been painted (addKeys leaves it
    -- unset), as KOReader's own _refresh does.
    function VirtualKeyboard:_refresh(want_flash, fullscreen)
        if fullscreen or not self.swype_mvp_side_bands then
            return original_refresh(self, want_flash, fullscreen)
        end
        local refresh_type = want_flash and "flashui" or "ui"
        adapter.ui_manager:setDirty("all", function()
            local region = self.dimen and self.dimen.x
                and self.dimen:copy()
            for _, rect in ipairs(self.swype_mvp_side_bands or {}) do
                if rect.w > 0 then
                    region = region and region:combine(rect) or rect
                end
            end
            return refresh_type, region
        end)
    end

    function VirtualKeyboard:init()
        self.swype_mvp_closed = false
        self.swype_mvp_session = self.swype_mvp_session
            or adapter.input_session:new()
        self.swype_mvp_prefetch_controller = self.swype_mvp_prefetch_controller
            or adapter.prefetch_controller:new(
                adapter.dictionary_store,
                adapter.ui_manager,
                function() return self.swype_mvp_trace ~= nil end,
                adapter.prefetch_batch_size,
                adapter.prefetch_work_ms)
        adapter.dictionary_controller:initialize(self)
        original_init(self)
    end

    function VirtualKeyboard:addKeys()
        adapter.key_adapter:ensureInstalled()
        self:free()
        self.layout = {}
        local row_count = #self.KEYS + 1
        local screen = self:_swypeScreen()
        -- One-handed, the keys block has its own place and size; while
        -- resizing, the draft's.
        local resize = self.swype_mvp_resize
        local block = resize and resize.draft
        if not block then
            local state = adapter.one_handed:state(screen)
            block = state.enabled and state or nil
        end
        self.height = block and block.height
            and adapter.one_handed.toPx(block.height, screen)
            or self:_swypeNormalHeight()
        local border = adapter.size.border.default
        local inset = border + self.padding
        local area = block
            and adapter.one_handed.layout(block, screen, inset)
        -- One-handed, only the keys frame is drawn: area.frame_w wide, at
        -- area.frame_x. The page shows beside it.
        local inner_w = area and area.inner_w or self.width - 2 * inset
        local inner_h = self.height - 2 * inset
        local keys_width = area
            and inner_w + 2 * self.padding + 2 * self.key_padding
            or self.width
        local base_key_width = math.floor((keys_width
            - (#self.KEYS[1] + 1) * self.key_padding - 2 * self.padding)
            / #self.KEYS[1])
        local base_key_height = math.floor((self.height
            - (row_count + 1) * self.key_padding - 2 * self.padding)
            / row_count)
        -- One word's step for a slide from backspace.
        self.swype_mvp_key_width = base_key_width
        local h_key_padding = adapter.horizontal_span:new{
            width = self.key_padding,
        }
        local v_key_padding = adapter.vertical_span:new{
            width = self.key_padding,
        }
        local vertical_group = adapter.vertical_group:new{
            allow_mirroring = false,
        }
        local handle = area and self:_swypeHandle(base_key_width,
            base_key_height, block, screen)
        self.swype_mvp_handle = handle
        local row_options = {
            width = keys_width,
            height = base_key_height,
            key_padding = self.key_padding,
            padding = self.padding,
            horizontal_padding = h_key_padding,
            handle = handle and { widget = handle, width = base_key_width,
                side = area.handle_side } or nil,
        }
        -- Kept to rebuild the row, in the same place, when its words
        -- change (_swypeRebuildCandidateRow).
        self.swype_mvp_candidate_row_options = row_options
        self.swype_mvp_candidate_group = vertical_group
        local candidate_row = adapter.keyboard_ui:createCandidateRow(self,
            row_options)
        self.swype_mvp_candidate_keys = candidate_row.keys
        table.insert(vertical_group, candidate_row.widget)
        table.insert(self.layout, candidate_row.layout)
        table.insert(vertical_group, v_key_padding)

        for row_index = 1, #self.KEYS do
            local horizontal_group = adapter.horizontal_group:new{
                allow_mirroring = false,
            }
            local layout_row = {}
            for key_index = 1, #self.KEYS[row_index] do
                local definition = self.KEYS[row_index][key_index]
                local key_chars = definition[self.keyboard_layer]
                local key
                local label
                local alt_label
                local width_factor
                if type(key_chars) == "table" then
                    key = key_chars[1]
                    label = key_chars.label
                    alt_label = key_chars.alt_label
                    width_factor = key_chars.width
                else
                    key = key_chars
                    key_chars = nil
                end
                width_factor = width_factor or definition.width
                    or self.KEYS[row_index].width or 1.0
                local key_width = math.floor(
                    (base_key_width + self.key_padding) * width_factor)
                    - self.key_padding
                label = label or definition.label or key
                if label == "" and self.shiftmode
                        and (not self.release_shift or self.symbolmode) then
                    key = label
                    label = ""
                end
                local is_space = key == " "
                if is_space then
                    alt_label = self:_swypeDictionaryLabel()
                end
                local is_globe = self.utf8mode_keys[label] ~= nil
                if is_globe then
                    alt_label = adapter.one_handed.HINT
                end
                local virtual_key = adapter.virtual_key:new{
                    key = key,
                    key_chars = key_chars,
                    icon = definition.icon,
                    label = label,
                    alt_label = alt_label,
                    bold = definition.bold,
                    keyboard = self,
                    width = key_width,
                    height = base_key_height,
                }
                if not virtual_key.key_chars and label ~= "" then
                    virtual_key.swipe_callback = nil
                end
                if is_space then
                    self.swype_mvp_language_key = virtual_key
                    -- With one language, holding space just types a space
                    -- when the finger lifts.
                    virtual_key.hold_callback = function()
                        if self:_swypeToggleDictionary() then
                            virtual_key.ignore_key_release = true
                        end
                    end
                    virtual_key.hold_cb_is_popup = false
                end
                if is_globe then
                    self:_swypeWireGlobeKey(virtual_key)
                end
                table.insert(horizontal_group, virtual_key)
                table.insert(layout_row, virtual_key)
                if key_index ~= #self.KEYS[row_index] then
                    table.insert(horizontal_group, h_key_padding)
                end
            end
            table.insert(vertical_group, horizontal_group)
            table.insert(self.layout, layout_row)
            if row_index ~= #self.KEYS then
                table.insert(vertical_group, v_key_padding)
            end
        end

        -- Also what shows between the suggestion boxes.
        self.swype_mvp_frame_background =
            adapter.settings:nilOrTrue("keyboard_key_border")
                and adapter.blitbuffer.COLOR_LIGHT_GRAY
                or adapter.blitbuffer.COLOR_WHITE
        local keyboard_frame = adapter.frame_container:new{
            margin = 0,
            bordersize = border,
            background = self.swype_mvp_frame_background,
            radius = 0,
            padding = self.padding,
            allow_mirroring = false,
            adapter.center_container:new{
                dimen = adapter.geometry:new{ w = inner_w, h = inner_h },
                vertical_group,
            },
        }
        local bottom_child = keyboard_frame
        self.swype_mvp_side_bands = nil
        if area then
            local frame_size = keyboard_frame:getSize()
            bottom_child = adapter.horizontal_group:new{
                allow_mirroring = false,
                adapter.side_band:create(area.frame_x, frame_size.h),
                keyboard_frame,
                adapter.side_band:create(area.after, frame_size.h),
            }
            -- KOReader refreshes only the keys' area when the keyboard
            -- shows or closes; hatched strips need their own refresh.
            if adapter.side_band:hatched() then
                local top = adapter.screen:getHeight() - frame_size.h
                self.swype_mvp_side_bands = {
                    adapter.geometry:new{ x = 0, y = top,
                        w = area.frame_x, h = frame_size.h },
                    adapter.geometry:new{
                        x = area.frame_x + frame_size.w, y = top,
                        w = area.after, h = frame_size.h },
                }
            end
        end
        if resize then
            bottom_child = self:_swypeResizeLayer(bottom_child, area,
                inset, inner_w, inner_h)
        end
        self[1] = adapter.bottom_container:new{
            dimen = adapter.screen:getSize(),
            bottom_child,
        }
        keyboard_frame.dimen = keyboard_frame:getSize()
        self.dimen = keyboard_frame.dimen
        adapter.keyboard_ui:registerGestureRanges(self)
    end

    function VirtualKeyboard:_swypeScreen()
        return {
            w = adapter.screen:getWidth(),
            h = adapter.screen:getHeight(),
            dpi = adapter.screen:getDPI(),
        }
    end

    -- The height from Ligature's Keyboard size setting.
    function VirtualKeyboard:_swypeNormalHeight()
        return adapter.screen:scaleBySize(
            adapter.key_adapter:keyHeight() * (#self.KEYS + 1))
    end

    -- The ◨ handle at the end of the suggestion row. Swipe up to leave,
    -- outwards (towards the edge the keys would move to) to move them
    -- there, or inwards, over the keys, to resize. Tap or hold opens
    -- KOReader's own key popup as one row laid out the same way: move on
    -- the outer side, leave in the middle, resize on the inner side.
    function VirtualKeyboard:_swypeHandle(width, height, block, screen)
        local keyboard = self
        local icon_dir = adapter.icon_dir
        local target = adapter.one_handed.target(block, screen)
        local outward = target == "left" and "west" or "east"
        local inward = target == "left" and "east" or "west"
        local handle
        local function closePopup()
            if handle.popup then
                adapter.ui_manager:close(handle.popup)
                handle.popup = nil
            end
        end
        local function leave()
            closePopup()
            keyboard:_swypeSetOneHanded(function(one_handed, s)
                one_handed:setEnabled(s, false)
            end)
        end
        local function move()
            closePopup()
            keyboard:_swypeSetOneHanded(function(one_handed, s)
                one_handed:moveToTarget(s)
            end)
        end
        local function resize()
            closePopup()
            keyboard:_swypeStartResize()
        end
        handle = adapter.virtual_key:new{
            key = adapter.one_handed.HINT,
            label = adapter.one_handed.HINT,
            is_ligature_handle = true,
            -- Every entry keeps a plain string key: VirtualKeyPopup's
            -- "key = v.key or v" falls back to the whole table otherwise,
            -- which addChar cannot take a swipe fallback string from.
            key_chars = {
                [1] = { key = "leave", icon = icon_dir .. "/leave.svg" },
                [outward] = { key = "move",
                    icon = icon_dir .. "/" .. target .. ".svg" },
                [outward .. "_func"] = move,
                [inward] = { key = "resize",
                    icon = icon_dir .. "/resize.svg" },
                [inward .. "_func"] = resize,
            },
            keyboard = keyboard,
            width = width,
            height = height,
        }
        -- The callback swap from _swypeWireGlobeKey: while the popup is
        -- built, the centre key reads handle.callback as its own, so it
        -- leaves; afterwards it is tap again.
        local function open()
            -- Without KOReader's popup class, only the swipes work.
            if not adapter.virtual_key_popup then
                return
            end
            handle.callback = leave
            local popup = adapter.virtual_key_popup:new{
                parent_key = handle,
            }
            handle.popup = popup
            -- A tap outside or Back closes it too; forget it either way.
            local closed = popup.onCloseWidget
            popup.onCloseWidget = function(widget)
                if handle.popup == widget then
                    handle.popup = nil
                end
                return closed(widget)
            end
            keyboard:_swypePlainPopup(popup, handle)
            handle.callback = open
            -- KOReader sets this when it nudges the popup off an edge, to
            -- skip the first lift; ours never opens under the finger.
            handle.ignore_key_release = nil
        end
        handle.callback = open
        handle.hold_callback = open
        handle.hold_cb_is_popup = true
        -- A slanting swipe up counts as its side. Any other direction
        -- must not fall back to typing the handle's own key.
        local swipes = { north = leave,
            [outward] = move, ["north" .. outward] = move,
            [inward] = resize, ["north" .. inward] = resize }
        handle.swipe_callback = function(ges)
            local key_function = swipes[ges.direction]
            if key_function then
                key_function()
            end
        end
        return handle
    end

    -- Redraws KOReader's popup as one white row with thin grey lines
    -- between the keys, just above the keyboard and flush with its edge
    -- at the handle's end. A swipe on one of its keys must not fall back
    -- to typing the key either.
    function VirtualKeyboard:_swypePlainPopup(popup, handle)
        local white = adapter.blitbuffer.COLOR_WHITE
        local position = popup[1]
        local frame = position[1]
        local centre = frame[1]
        local rows = centre[1]
        local row = rows[1]
        local keys = popup.layout[1]
        local line_w = adapter.size.line.medium
        for index = #row, 1, -1 do
            row[index] = nil
        end
        for index, key in ipairs(keys) do
            if index > 1 then
                table.insert(row, adapter.line_widget:new{
                    background = adapter.blitbuffer.COLOR_LIGHT_GRAY,
                    dimen = adapter.geometry:new{
                        w = line_w, h = key.height },
                })
            end
            table.insert(row, key)
            key[1].background = white
            -- KOReader builds icon keys as plain images: without alpha,
            -- which paints our transparent SVGs as black squares, and
            -- kept in their original colours in night mode, which leaves
            -- them black on the inverted keys.
            if key.icon and key[1][1][1] then
                key[1][1][1].alpha = true
                key[1][1][1].original_in_nightmode = false
            end
            key.swipe_callback = nil
            -- KOReader skips the first lift on the centre key, which it
            -- expects under the finger; ours is not.
            if key._onHoldReleaseKey then
                key.onHoldReleaseKey = key._onHoldReleaseKey
                key.onPanReleaseKey = key._onPanReleaseKey
            end
        end
        row:resetLayout()
        rows:resetLayout()

        frame.background = white
        frame.padding = 0
        centre.dimen.w = #keys * handle.width + (#keys - 1) * line_w
        centre.dimen.h = handle.height
        local border = frame.bordersize
        local w = centre.dimen.w + 2 * border
        local h = centre.dimen.h + 2 * border
        -- popup.dimen is this same table, which its refreshes use.
        frame.dimen.w, frame.dimen.h = w, h

        -- self.dimen is the keys frame, placed when it was painted.
        local board, key_box = self.dimen, handle[1].dimen
        -- Flush with the keyboard's edge at the handle's end.
        local x = board.x
        if key_box.x + key_box.w / 2 > board.x + board.w / 2 then
            x = board.x + board.w - w
        end
        position.dimen.x = math.max(0, math.min(x, position.dimen.w - w))
        -- Its bottom border lies on the keyboard's top one, not above it.
        position.dimen.y = math.max(0, board.y - h + border)
    end

    -- Tap 🌐 for KOReader's layout menu, which KOReader opens on hold;
    -- hold it to switch one-handed mode when the finger lifts.
    function VirtualKeyboard:_swypeWireGlobeKey(key)
        local open_menu = key.hold_callback
        if not open_menu then
            return
        end
        local keyboard = self
        local function close_popup()
            if key.popup then
                adapter.ui_manager:close(key.popup)
            end
        end
        local function tap()
            -- The layout popup's centre key runs this key's tap action,
            -- read while the popup is built: there it closes the popup.
            key.callback = close_popup
            open_menu()
            -- KOReader sets this when the popup is clamped at the screen
            -- edge, to swallow the hold-release under a finger still down
            -- from opening it. No finger is down after a tap.
            key.ignore_key_release = nil
            key.callback = tap
        end
        key.callback = tap
        -- Switching may rebuild the dialog and its keyboard, which must not
        -- happen under a finger that is still down.
        key.hold_callback = function()
            keyboard.swype_mvp_switch_on_lift = true
        end
        key.hold_cb_is_popup = false
    end

    function VirtualKeyboard:_swypeTakeLift()
        -- Holding space switched language; its layout rebuilds the
        -- keyboard now that no finger is down.
        local layout = self.swype_mvp_layout_on_lift
        if layout then
            self.swype_mvp_layout_on_lift = nil
            self:setKeyboardLayout(layout)
            return true
        end
        if not self.swype_mvp_switch_on_lift then
            return false
        end
        self.swype_mvp_switch_on_lift = nil
        self:_swypeSetOneHanded(function(one_handed, screen)
            one_handed:toggle(screen)
        end)
        return true
    end

    -- Saves a one-handed change through change(one_handed, screen), then
    -- rebuilds the keys.
    function VirtualKeyboard:_swypeSetOneHanded(change)
        change(adapter.one_handed, self:_swypeScreen())
        self:_swypeRebuild()
    end

    -- The keys frame may have moved or changed width, so the whole bottom
    -- band repaints, not just its own (possibly stale) dimen. A shorter
    -- keyboard uncovers part of what was under the taller one, so the
    -- dirty rectangle spans the taller of the two heights.
    local function setBottomDirty(keyboard, old_height, refresh_type)
        local tallest = math.max(old_height, keyboard.height)
        adapter.ui_manager:setDirty("all", refresh_type, adapter.geometry:new{
            x = 0,
            y = adapter.screen:getHeight() - tallest,
            w = keyboard.width,
            h = tallest,
        })
    end

    -- Rebuilds the keys from the saved state. A new height goes through the
    -- dialog, which builds a new keyboard from the saved settings, so this
    -- one is not touched after that.
    function VirtualKeyboard:_swypeRebuild()
        local old_height = self.height
        self:_swypeReset()
        self:addKeys()
        local parent = self.inputbox and self.inputbox.parent
        if self.height ~= old_height and parent
                and parent.onKeyboardHeightChanged then
            parent:onKeyboardHeightChanged()
            return
        end
        setBottomDirty(self, old_height, "flashui")
    end

    -- Resize mode starts from the saved block at its actual height, which
    -- may be nil for the normal height; the frame draws over it.
    function VirtualKeyboard:_swypeStartResize()
        local screen = self:_swypeScreen()
        local state = adapter.one_handed:state(screen)
        self.swype_mvp_resize = {
            draft = {
                left = state.left,
                width = state.width,
                height = state.height,
            },
            start_height = self.height,
        }
        self:_swypeReset()
        self:addKeys()
        self:_refresh(true)
    end

    -- The faded keys take no gestures while resizing; the frame over them
    -- takes the drags.
    function VirtualKeyboard:_swypeResizeLayer(bottom_child, area, inset,
            inner_w, inner_h)
        local keyboard = self
        for _, row in ipairs(self.layout) do
            for _, key in ipairs(row) do
                key.ges_events = {}
            end
        end
        if self.swype_mvp_handle then
            self.swype_mvp_handle.ges_events = {}
        end
        local frame = adapter.resize_frame:create(self, {
            width = self.width,
            height = self.height,
            keys = { x = area.frame_x + inset, y = inset,
                w = inner_w, h = inner_h },
            on_reset = function() keyboard:_swypeResetResize() end,
            on_done = function() keyboard:_swypeFinishResize() end,
        })
        return adapter.overlap_group:new{
            allow_mirroring = false,
            bottom_child,
            frame,
        }
    end

    function VirtualKeyboard:_swypeResizeDrag()
        local screen = self:_swypeScreen()
        local one_handed = adapter.one_handed
        -- Only a top-corner drag from a nil (normal) height needs this, to
        -- have a number to drag from.
        local normal_height = one_handed.toMM(
            self:_swypeNormalHeight(), screen)
        return function(start, grip, dx, dy)
            return one_handed.drag(start, grip, one_handed.toMM(dx, screen),
                one_handed.toMM(dy, screen), screen, normal_height)
        end
    end

    -- Rebuilds the faded keys at the draft.
    function VirtualKeyboard:_swypeRedrawResize()
        if not self.swype_mvp_resize then
            return
        end
        local old_height = self.height
        self:addKeys()
        setBottomDirty(self, old_height, "ui")
    end

    function VirtualKeyboard:_swypeResizePan(ges)
        local resize = self.swype_mvp_resize
        if not resize or not ges then
            return false
        end
        if not resize.drag and not adapter.resize_frame:begin(resize,
                ges.start_pos or ges.pos) then
            return false
        end
        if adapter.resize_frame:track(resize, ges.pos,
                self:_swypeResizeDrag()) then
            local keyboard = self
            adapter.resize_frame:queueRedraw(resize, function()
                keyboard:_swypeRedrawResize()
            end)
        end
        return true
    end

    function VirtualKeyboard:_swypeResizeRelease(ges)
        local resize = self.swype_mvp_resize
        if not resize or not ges then
            return false
        end
        if not resize.drag then
            -- A quick flick arrives as one swipe, from where it started.
            if ges.ges ~= "swipe"
                    or not adapter.resize_frame:begin(resize, ges.pos) then
                return false
            end
        end
        adapter.resize_frame:finish(resize, ges.end_pos or ges.pos,
            self:_swypeResizeDrag())
        adapter.resize_frame:cancelRedraw(resize)
        self:_swypeRedrawResize()
        return true
    end

    function VirtualKeyboard:_swypeResetResize()
        local resize = self.swype_mvp_resize
        if not resize then
            return
        end
        adapter.resize_frame:cancelRedraw(resize)
        local screen = self:_swypeScreen()
        resize.draft = adapter.one_handed.reset(resize.draft, screen)
        self:_swypeRedrawResize()
    end

    function VirtualKeyboard:_swypeFinishResize()
        local resize = self.swype_mvp_resize
        if not resize then
            return
        end
        adapter.resize_frame:cancelRedraw(resize)
        self.swype_mvp_resize = nil
        local screen = self:_swypeScreen()
        local normal = adapter.one_handed.toMM(self:_swypeNormalHeight(),
            screen)
        local draft = resize.draft
        adapter.one_handed:update(screen, function(state)
            state.enabled = true
            state.left = draft.left
            state.width = draft.width
            -- Left at the normal height, the keys follow Ligature's
            -- Keyboard size setting.
            state.height = draft.height
                and math.abs(draft.height - normal) >= 0.5
                and draft.height or nil
        end)
        -- Only the keys were redrawn while resizing: measure any height
        -- change from before it began.
        self.height = resize.start_height
        self:_swypeRebuild()
    end

    function VirtualKeyboard:_swypeScheduleWarmUp(delay)
        adapter.dictionary_controller:scheduleWarmUp(self, delay)
    end

    function VirtualKeyboard:_swypeRefreshSideBands()
        for _, rect in ipairs(self.swype_mvp_side_bands or {}) do
            if rect.w > 0 then
                adapter.ui_manager:setDirty(nil, "ui", rect)
            end
        end
    end

    function VirtualKeyboard:onShow()
        self.swype_mvp_closed = false
        local result = original_show(self)
        self:_swypeRefreshSideBands()
        self:_swypeScheduleWarmUp()
        adapter.dictionary_controller:scheduleLanguageSetup(self)
        return result
    end

    function VirtualKeyboard:onCloseWidget()
        self.swype_mvp_closed = true
        self.swype_mvp_pending_space = nil
        self.swype_mvp_tapped_word = nil
        self.swype_mvp_switch_on_lift = nil
        if self.swype_mvp_layout_on_lift then
            -- Closed before the lift: the next keyboard takes the layout.
            self.swype_mvp_layout_on_lift = nil
            adapter.dictionary_controller:followLanguage(nil,
                self.swype_mvp_dictionary)
        end
        if self.swype_mvp_resize then
            adapter.resize_frame:cancelRedraw(self.swype_mvp_resize)
            self.swype_mvp_resize = nil
        end
        -- Only the keyboard may be closing, the text box staying on
        -- screen: take a slide's highlight off it.
        adapter.text_highlight:clear(self)
        self.swype_mvp_delete_slide = nil
        self.swype_mvp_delete_starts = nil
        self:_swypeReset()
        adapter.dictionary_controller:stopWarmUp(self)
        self:_swypeCancelBucketPrefetch()
        self:_swypeCommitPendingContext()
        self:_swypeSaveContext()
        -- The keyboard object is used again when the text box reopens it,
        -- so the row must be empty by then. The controller's own clear
        -- paints nothing, unlike the one a swipe starts with.
        adapter.input_controller:clearCandidateState(self)
        if self.swype_mvp_candidate_keys then
            self:_swypeRebuildCandidateRow(false)
        end
        self:_swypeRefreshSideBands()
        return original_close_widget(self)
    end

    function VirtualKeyboard:isSwypeMvpEnabled()
        return adapter.settings:nilOrTrue("keyboard_swype_mvp_enabled")
            and not self.symbolmode and not self.umlautmode
            and not self.swype_mvp_resize
    end

    function VirtualKeyboard:_swypeKeyAt(pos)
        return adapter.keyboard_geometry:keyAt(
            self.layout, pos, self.swype_mvp_normalization_profile)
    end

    -- Like _swypeKeyAt, but a start on a number key counts as a start on the
    -- letter key below it.
    function VirtualKeyboard:_swypeStartKeyAt(pos)
        return adapter.keyboard_geometry:startKeyAt(
            self.layout, pos, self.swype_mvp_normalization_profile)
    end

    function VirtualKeyboard:_swypeEndpointLetters(pos, exact_last)
        return adapter.keyboard_geometry:endpointLetters(
            self.layout, pos, exact_last,
            self.swype_mvp_normalization_profile)
    end

    function VirtualKeyboard:_swypeDrawTraceSegment(previous, current)
        adapter.trace_renderer:drawSegment(
            self.swype_mvp_trace, previous, current)
    end

    function VirtualKeyboard:_swypeClearTracePixels()
        adapter.trace_renderer:clear(self.swype_mvp_trace)
    end

    function VirtualKeyboard:_swypeCancelBucketPrefetch()
        self.swype_mvp_prefetch_controller:cancel()
    end

    function VirtualKeyboard:_swypeScheduleBucketPrefetch()
        local trace = self.swype_mvp_trace
        local priority_lasts
        if trace and trace.points and #trace.points > 0
                and trace.letters and #trace.letters > 0 then
            priority_lasts = self:_swypeEndpointLetters(
                trace.points[#trace.points], trace.letters[#trace.letters])
        end
        self.swype_mvp_prefetch_controller:schedule(
            trace, self.swype_mvp_dictionary or "en", priority_lasts)
    end

    function VirtualKeyboard:_swypeReset(keep_prefetch)
        adapter.gesture_controller:reset(self, keep_prefetch)
    end

    function VirtualKeyboard:_swypePickCandidates(signature, limit, trace_info)
        local key_centers = trace_info
            and adapter.keyboard_geometry:keyCenters(
                self.layout, self.swype_mvp_normalization_profile) or {}
        return adapter.recognition_engine:pickCandidates{
            signature = signature,
            limit = limit,
            dictionary = self.swype_mvp_dictionary or "en",
            trace_info = trace_info,
            key_centers = key_centers,
            start_letters = function(first)
                return adapter.keyboard_geometry:startLetters(self.layout,
                    trace_info.points and trace_info.points[1], first,
                    self.swype_mvp_normalization_profile)
            end,
            endpoint_letters = function(last)
                return self:_swypeEndpointLetters(
                    trace_info.endpoint_pos, last)
            end,
            context_bonus = function(previous_word, word)
                return self:_swypeContextBonus(previous_word, word)
            end,
            word_uses = function(word)
                return self:_swypeWordUses(word)
            end,
            normalization_profile = self.swype_mvp_normalization_profile,
        }
    end

    -- Words completing a tapped-out word: prefix is its letters as a
    -- signature, typed the word as typed, lowercased.
    function VirtualKeyboard:_swypeCompleteWord(prefix, typed, previous_word,
            limit)
        return adapter.recognition_engine:completeWord{
            prefix = prefix,
            typed = typed,
            limit = limit,
            dictionary = self.swype_mvp_dictionary or "en",
            normalization_profile = self.swype_mvp_normalization_profile,
            previous_word = previous_word,
            context_bonus = function(previous, word)
                return self:_swypeContextBonus(previous, word)
            end,
            word_uses = function(word)
                return self:_swypeWordUses(word)
            end,
            full = true,
            only_loaded = true,
        }
    end

    function VirtualKeyboard:_swypeGetPreviousWord()
        return adapter.input_controller:getPreviousWord(self)
    end

    function VirtualKeyboard:_swypeContextBonus(previous_word, word)
        return adapter.input_controller:contextBonus(previous_word, word,
            self.swype_mvp_dictionary or "en")
    end

    function VirtualKeyboard:_swypeWordUses(word)
        return adapter.input_controller:wordUses(word)
    end

    -- The keyboard, for the touch offset (see TouchOffset.mode), with its
    -- letter keys.
    function VirtualKeyboard:_swypeTouchMode(keys)
        local screen = self:_swypeScreen()
        return adapter.touch_model.mode(
            adapter.one_handed:state(screen).enabled, keys, screen.w)
    end

    -- For a finished swipe: the shift, in pixels, that recognition should
    -- read it with (nil when there is none), and the letter keys it was
    -- worked out for.
    function VirtualKeyboard:_swypeTouchShift()
        local keys = adapter.keyboard_geometry:letterKeys(self.layout,
            self.swype_mvp_normalization_profile)
        return adapter.touch_model:pixelShift(self:_swypeTouchMode(keys),
            keys), keys
    end

    -- What a finished swipe teaches the touch offset once its word is
    -- kept (see TouchOffset.sample), over the letter keys its shift was
    -- worked out for.
    function VirtualKeyboard:_swypeTouchSample(trace_info)
        local keys = trace_info and trace_info.touch_keys
        if not keys then
            return nil
        end
        return adapter.touch_model.sample(self:_swypeTouchMode(keys),
            trace_info.points, keys, function(point)
                return self:_swypeKeyAt(point) ~= nil
            end)
    end

    function VirtualKeyboard:_swypeCommitPendingContext()
        adapter.input_controller:commitPendingContext(self)
    end

    function VirtualKeyboard:_swypeSaveContext()
        adapter.input_controller:saveContext()
    end

    function VirtualKeyboard:_swypeDictionaryLabel()
        return adapter.dictionary_controller:label(self)
    end

    function VirtualKeyboard:_swypeToggleDictionary()
        return adapter.dictionary_controller:toggle(self)
    end

    function VirtualKeyboard:_swypeSetDictionary(dictionary, layout_on_lift)
        return adapter.dictionary_controller:setDictionary(self, dictionary,
            layout_on_lift)
    end

    function VirtualKeyboard:_swypeRefreshCandidateRow(refresh_type)
        adapter.keyboard_ui:refreshCandidateRow(self, refresh_type)
    end

    -- A word's width on a suggestion key, in the keys' font.
    function VirtualKeyboard:_swypeMeasureLabel(word, bold)
        if word == "" or word == " " then
            return 0
        end
        local size = adapter.key_adapter:keyFontSize()
            or adapter.settings:readSetting("keyboard_key_font_size", 22)
        local widget = adapter.text_widget:new{
            text = word,
            face = adapter.font:getFace("infont", size),
            bold = bold or adapter.settings:isTrue("keyboard_key_bold"),
        }
        local width = widget:getWidth()
        widget:free()
        return width
    end

    -- Space kept free inside each suggestion box, each side: 1.5 mm.
    function VirtualKeyboard:_swypeLabelPad()
        return math.floor(1.5 * adapter.screen:getDPI() / 25.4 + 0.5)
    end

    -- Shrinks a key's label a font size at a time until it fits
    -- max_width, as KOReader does with less room to spare.
    function VirtualKeyboard:_swypeFitLabel(key, max_width)
        local label = key.swype_mvp_label_widget
        local center = key[1] and key[1][1]
        if not label or not center or center[1] ~= label then
            return
        end
        while label:getWidth() > max_width do
            local size = label.face.orig_size - 1
            if size < 8 then
                break
            end
            -- After getWidth, KOReader may have swapped in the bold face;
            -- built from it, the smaller label is just as bold.
            local smaller = adapter.text_widget:new{
                text = label.text,
                face = adapter.font:getFace(label.face.orig_font, size),
                bold = label.bold,
                fgcolor = label.fgcolor,
            }
            label:free()
            label = smaller
        end
        center[1] = label
        key.swype_mvp_label_widget = label
    end

    -- Builds a new suggestion row when its words change and puts it
    -- where the old one was. Returns true when it changed.
    function VirtualKeyboard:_swypeRebuildCandidateRow(refresh_type)
        -- New candidate keys take live gestures as soon as they are made,
        -- ahead of the resize frame's own layer taking over the drags.
        -- addKeys rebuilds the row itself on reset, redraw and finish, so
        -- skip a rebuild here and leave the faded row alone until then.
        if self.swype_mvp_resize then
            return false
        end
        local session = self.swype_mvp_session
        local old_keys = self.swype_mvp_candidate_keys or {}
        local words = adapter.candidate_row.words(session:getCandidates(),
            session:getPersonalOffer(), session:getUndo() ~= nil)
        local same = #old_keys == #words
        for index, key in ipairs(old_keys) do
            same = same and key.label == words[index]
        end
        if same then
            return false
        end
        -- Where the old row is on screen: its keys and the handle. The
        -- row's first child, the handle on the left or else the first
        -- key, is its left edge; all share its top and height.
        local region
        local parts = { self.swype_mvp_handle }
        for _, key in ipairs(old_keys) do
            parts[#parts + 1] = key
        end
        for _, part in ipairs(parts) do
            -- The frame's dimen gets its x and y only once painted.
            local dimen = part[1] and part[1].dimen
            if dimen and dimen.x then
                region = region and region:combine(dimen) or dimen:copy()
            end
        end
        -- VirtualKey:paintTo widens and heightens a key's dimen by the
        -- key padding for its touch area, and the group sizes children by
        -- dimen: the handle, painted in the old row, would push the new
        -- row's keys right and down. Set in place, as its gesture ranges
        -- hold this table; the next paint widens it again.
        local handle = self.swype_mvp_handle
        if handle and handle.dimen then
            handle.dimen.w = handle.width
            handle.dimen.h = handle.height
        end
        -- Box widths always sum to the same row width, so the group's
        -- cached size and offsets stay right for the new row.
        local row = adapter.keyboard_ui:createCandidateRow(self,
            self.swype_mvp_candidate_row_options)
        self.swype_mvp_candidate_group[1] = row.widget
        self.layout[1] = row.layout
        self.swype_mvp_candidate_keys = row.keys
        -- The handle moves to the new row, so only the old keys go.
        for _, key in ipairs(old_keys) do
            key:free()
        end
        -- false: the keyboard is closing, so only swap the row in.
        if region and refresh_type ~= false then
            -- Clear the old boxes and gaps, then draw the new row there.
            adapter.screen.bb:paintRect(region.x, region.y, region.w,
                region.h, self.swype_mvp_frame_background)
            adapter.ui_manager:widgetRepaint(row.widget, region.x, region.y)
            adapter.ui_manager:setDirty(nil, refresh_type, region)
        end
        return true
    end

    function VirtualKeyboard:_swypeRefreshLanguageIndicator(refresh_type)
        adapter.keyboard_ui:refreshLanguageIndicator(self, refresh_type)
    end


    function VirtualKeyboard:_swypeClearCandidateState()
        -- A swipe starting is an edit: the session would lose the undo
        -- without a redraw and leave a dead Undo box.
        adapter.input_controller:dropUndo(self)
        adapter.input_controller:clearCandidateState(self)
    end

    function VirtualKeyboard:_swypeClearCandidateRow(refresh_type)
        adapter.input_controller:clearCandidateRow(self, refresh_type)
    end

    function VirtualKeyboard:_swypeScreenRect()
        return adapter.screen:getSize()
    end

    -- A slide from backspace is starting: how many words before the
    -- cursor it can pick, or 0 to leave it to KOReader. Input method
    -- layouts compose their own text, passwords show only stars, and
    -- read-only text cannot change.
    function VirtualKeyboard:_swypeDeleteSlideBegin()
        adapter.text_highlight:clear(self)
        self.swype_mvp_delete_starts = nil
        local inputbox = self.inputbox
        -- Switching Ligature off restores KOReader's own backspace; while
        -- the keyboard is being resized, its keys are not for typing.
        -- (Not isSwypeMvpEnabled: the symbol layers keep the slide.)
        if not adapter.settings:nilOrTrue("keyboard_swype_mvp_enabled")
                or self.swype_mvp_resize
                or self.uwrap_func or not inputbox or inputbox.readonly
                or inputbox.text_type == "password"
                or (inputbox.isTextEditable
                    and not inputbox:isTextEditable())
                or not inputbox.charlist or not inputbox.charpos then
            return 0
        end
        local starts = adapter.word_delete.boundaries(
            inputbox.charlist, inputbox.charpos)
        self.swype_mvp_delete_starts = starts
        return #starts
    end

    function VirtualKeyboard:_swypeDeleteSlideShow(words)
        local starts = self.swype_mvp_delete_starts
        local from = words > 0 and starts and starts[words]
        if from then
            adapter.text_highlight:show(self, from,
                self.inputbox.charpos - 1)
        else
            adapter.text_highlight:clear(self)
        end
    end

    function VirtualKeyboard:_swypeDeleteSlideDelete(words)
        local starts = self.swype_mvp_delete_starts
        self.swype_mvp_delete_starts = nil
        adapter.text_highlight:clear(self)
        local from = starts and starts[words]
        if from then
            adapter.input_controller:deleteBefore(self, from)
        end
    end

    function VirtualKeyboard:_swypeSelectCandidate(candidate)
        adapter.input_controller:selectCandidate(self, candidate)
    end

    function VirtualKeyboard:_swypeBlockCandidate(candidate)
        return adapter.input_controller:blockCandidate(self, candidate)
    end

    function VirtualKeyboard:_swypeAddPersonalWord()
        return adapter.input_controller:addPersonalWord(self)
    end

    function VirtualKeyboard:_swypeUndoDelete()
        return adapter.input_controller:undoDelete(self)
    end

    function VirtualKeyboard:_swypeFinalizeSignature(signature, trace_info)
        return adapter.input_controller:finalizeSignature(
            self, signature, trace_info)
    end

    function VirtualKeyboard:onSwypeWordPan(_, ges)
        return adapter.gesture_controller:onPan(self, ges)
    end

    function VirtualKeyboard:onSwypeWordSwipe(_, ges, source_key)
        -- A slide from backspace whose lift landed on no key.
        if adapter.key_adapter:finishDeleteSlide(self, ges) then
            return true
        end
        return adapter.gesture_controller:onPathRelease(
            self, ges, source_key)
    end
    VirtualKeyboard.onSwypeWordMultiswipe = VirtualKeyboard.onSwypeWordSwipe

    function VirtualKeyboard:onSwypeWordPanRelease(_, ges)
        -- A slide from backspace whose lift landed on no key.
        if adapter.key_adapter:finishDeleteSlide(self, ges) then
            return true
        end
        return adapter.gesture_controller:onPanRelease(self, ges)
    end

    -- Catches the hold_release a hold always ends with, however far the
    -- lift lands from the globe key. A key's own onHoldReleaseKey still
    -- gets first refusal when the lift lands on it.
    function VirtualKeyboard:onSwypeHoldRelease(_, ges)
        return self:_swypeTakeLift()
    end

    function VirtualKeyboard:addChar(key, keep_swype_candidates)
        adapter.input_controller:addChar(
            self, key, keep_swype_candidates)
    end

    function VirtualKeyboard:delChar()
        adapter.input_controller:delChar(self)
    end

    -- The keyboard's cursor keys, and a slide along space, move the cursor
    -- through these. Ligature hears of each move here, as an input box
    -- without charpos (Ink-Away's, say) cannot show one. Where charpos can,
    -- a call that left it in place (left at the very start) moved nothing.
    -- Input method layouts wrap the input box's methods, not these.
    for _, name in ipairs({ "leftChar", "rightChar", "upLine", "downLine",
            "goToStartOfLine", "goToEndOfLine", "scrollUp", "scrollDown" }) do
        local original = VirtualKeyboard[name]
        if original then
            VirtualKeyboard[name] = function(self, ...)
                local inputbox = self.inputbox
                local before = inputbox and inputbox.charpos
                original(self, ...)
                if before == nil or before ~= inputbox.charpos then
                    adapter.input_controller:cursorMoved(self)
                end
            end
        end
    end

    -- KOReader's own backspace flick and hold delete text behind the
    -- controller's back.
    for _, name in ipairs({ "delWord", "delToStartOfLine" }) do
        local original = VirtualKeyboard[name]
        if original then
            VirtualKeyboard[name] = function(self, ...)
                original(self, ...)
                adapter.input_controller:textDeleted(self)
            end
        end
    end

    return VirtualKeyboard
end

return KoreaderAdapter
