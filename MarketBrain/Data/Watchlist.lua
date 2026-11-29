-- MarketBrain watchlist: items the player explicitly wants to track
MarketBrain = MarketBrain or {}
MarketBrain.Watchlist = {}
local Watchlist = MarketBrain.Watchlist

function Watchlist.All()
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  MARKETBRAIN_DB.watch = MARKETBRAIN_DB.watch or {}
  return MARKETBRAIN_DB.watch
end

function Watchlist.Add(itemID, name, icon)
  if not itemID then return false end
  local w = Watchlist.All()
  w[tostring(itemID)] = {
    id = itemID,
    name = name or MarketBrain.Util.ItemNameSafe(itemID) or select(2, MarketBrain.Util.GetItemInfoSafe(itemID) or nil),
    icon = icon or select(6, MarketBrain.Util.ItemInfoInstantSafe(itemID)),
    added = GetTime(),
  }
  MarketBrain.Events.Fire(MarketBrain.Events.WATCH_CHANGED)
  return true
end

function Watchlist.Remove(itemID)
  local w = Watchlist.All()
  if w[tostring(itemID)] then
    w[tostring(itemID)] = nil
    MarketBrain.Events.Fire(MarketBrain.Events.WATCH_CHANGED)
    return true
  end
  return false
end

function Watchlist.Contains(itemID)
  return Watchlist.All()[tostring(itemID)] ~= nil
end

function Watchlist.FindByName(query)
  query = (query or ""):gsub("^%s+", ""):gsub("%s+$", ""):lower()
  if query == "" then return nil end
  -- search cached item database via Auctionator's DB keys is not exposed; use
  -- GetItemInfo on candidates from our own scan cache instead.
  local best = nil
  for _, entry in pairs(MarketBrain.Scanner and MarketBrain.Scanner.Items or {}) do
    if entry.name and entry.name:lower():find(query, 1, true) then
      if not best or #entry.name < #best.name then
        best = entry
      end
    end
  end
  return best
end
