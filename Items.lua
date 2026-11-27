-- Earthmother's Guide: quest item buttons.
-- Copyright (C) 2026 Vard Ruun. Licensed under GPL-3.0-only; see LICENSE and NOTICE.md.
-- A quest on the panel that has a usable quest item (the kind Blizzard's quest tracker shows a
-- button for) gets a small button with the item's icon at the right end of its row. Click it
-- to use the item.
--
-- The buttons are secure, so they can only be shown, moved or changed out of combat. They are
-- anchored to UIParent, not to the panel, so the panel itself stays free to move and grow in
-- combat; if it does, a button whose row moved, scrolled away or went is made invisible (alpha is
-- allowed on secure frames in combat) and the buttons are put right as soon as combat ends.

local ADDON, ns = ...
ns = ns or _G.EarthmothersGuide

local pool = {}
local pending = false
local ICON = 22

local function call(fn, ...)
  if not fn then return nil end
  local ok, a, b, c = pcall(fn, ...)
  if ok then return a, b, c end
end

local function inCombat() return InCombatLockdown and InCombatLockdown() end

-- Item link, icon and count for a quest's special item, or nil.
local function questItem(questID)
  local idx = C_QuestLog and call(C_QuestLog.GetLogIndexForQuestID, questID)
  if not idx or idx <= 0 then return nil end
  local link, icon = call(GetQuestLogSpecialItemInfo, idx)
  if not link then return nil end
  -- the quest log can name an item you no longer carry (used up, not looted yet)
  local id = tonumber(link:match("item:(%d+)"))
  local count = id and (call(C_Item and C_Item.GetItemCount, id) or call(GetItemCount, id))
  if count ~= nil and count <= 0 then return nil end
  return link, icon, count
end
ns.QuestItem = questItem

local function newButton(i)
  local b = CreateFrame("Button", "EarthmothersGuideItemButton" .. i, UIParent,
    "SecureActionButtonTemplate,BackdropTemplate")
  b:SetSize(ICON, ICON)
  b:SetFrameStrata("MEDIUM")
  b:RegisterForClicks("AnyUp", "AnyDown")
  if b.SetBackdrop then
    b:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 8 })
    b:SetBackdropBorderColor(0.55, 0.42, 0.24, 1)
  end
  b.icon = b:CreateTexture(nil, "ARTWORK")
  b.icon:SetPoint("TOPLEFT", 2, -2)
  b.icon:SetPoint("BOTTOMRIGHT", -2, 2)
  b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormalSmall")
  b.count:SetPoint("BOTTOMRIGHT", -1, 1)
  b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
  b:SetScript("OnEnter", function(self)
    if self.link and GameTooltip then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      pcall(GameTooltip.SetHyperlink, GameTooltip, self.link)
      GameTooltip:Show()
    end
  end)
  b:SetScript("OnLeave", function() if GameTooltip then GameTooltip:Hide() end end)
  b:Hide()
  pool[i] = b
  return b
end

-- In combat: is button b still beside the row it was put on, with the same quest?
local function stillInPlace(b, panel)
  local row = b.row
  if not (panel and panel:IsShown() and row and row.used and row:IsShown()) then return false end
  if not (row.spec and row.spec.q == b.q) then return false end
  local top, right = row:GetTop(), row:GetRight()
  if not (top and right and b.top and math.abs(top - b.top) < 1 and math.abs(right - b.right) < 1) then
    return false
  end
  local viewTop, viewBottom = panel.scroll and panel.scroll:GetTop(), panel.scroll and panel.scroll:GetBottom()
  return not viewTop or (top <= viewTop + 1 and top - ICON >= (viewBottom or 0) - 1)
end

-- Put a button beside every visible quest row that has an item; hide the rest.
function ns.UpdateItemButtons()
  if inCombat() then
    pending = true
    local panel = _G.EarthmothersGuideFrame
    for _, b in ipairs(pool) do
      if b:IsShown() then b:SetAlpha(stillInPlace(b, panel) and 1 or 0) end
    end
    return
  end
  pending = false
  local panel = _G.EarthmothersGuideFrame
  local used = 0
  if panel and panel:IsShown() and ns.Setting("shown") ~= false and ns.Setting("itemButton") and panel.rows then
    local viewTop = panel.scroll and panel.scroll:GetTop()
    local viewBottom = panel.scroll and panel.scroll:GetBottom()
    for _, row in ipairs(panel.rows) do
      local spec = row.used and row.spec
      if spec and spec.q and spec.item and row:IsShown() then
        local link, icon, count = questItem(spec.q)
        local top, right = row:GetTop(), row:GetRight()
        -- only rows you can see: a row scrolled out of view has no button
        local visible = top and right and (not viewTop or (top <= viewTop + 1 and top - ICON >= (viewBottom or 0) - 1))
        if link and visible then
          used = used + 1
          local b = pool[used] or newButton(used)
          b.link = link
          b:SetAttribute("type", "item")
          b:SetAttribute("item", link)
          b.icon:SetTexture(icon)
          b.count:SetText((count and count > 1) and count or "")
          b:SetScale((panel:GetEffectiveScale() or 1) / (UIParent:GetEffectiveScale() or 1))
          b:ClearAllPoints()
          -- same units as the row (the button has the panel's scale): its top-right corner
          b:SetPoint("TOPRIGHT", UIParent, "BOTTOMLEFT", right, top)
          b:SetFrameLevel((panel:GetFrameLevel() or 0) + 10)
          b.row, b.q, b.top, b.right = row, spec.q, top, right
          b:SetAlpha(1)
          b:Show()
        end
      end
    end
  end
  for i = used + 1, #pool do pool[i]:Hide(); pool[i].row = nil end
end
-- older names, still used by settings and tests
ns.UpdateItemButton = ns.UpdateItemButtons
ns.PlaceItemButton = ns.UpdateItemButtons

ns.OnChange(function() ns.UpdateItemButtons() end)

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_REGEN_ENABLED")
f:RegisterEvent("BAG_UPDATE_DELAYED")
f:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_REGEN_ENABLED" then
    if pending then ns.UpdateItemButtons() end
  else
    ns.UpdateItemButtons()   -- item counts changed
  end
end)
