-- MarketBrain config
MarketBrain = MarketBrain or {}
MarketBrain.Config = {}
local Config = MarketBrain.Config

Config.DEFAULTS = {
  autoAnalyze = true,      -- re-run analysis after every Auctionator full scan
  tooltips = true,         -- show profit hints in item tooltips
  includeVendor = true,    -- consider buy-cheap -> sell-to-vendor flips
  minRoi = 10,             -- % minimal ROI to recommend a deal
  minProfitPerUnit = 500,  -- copper, minimal absolute profit per unit
  minAuctions = 2,         -- minimal number of live auctions for a recommendation
  maxRows = 60,            -- rows shown per tab
  ahDepositRate = 0.05,    -- auction house deposit (5% buyout posted, WoW Forever cata-ish rates vary)
  quickScanCategories = true, -- quick scan browses common categories instead of everything
}

function Config.Get(key)
  if MARKETBRAIN_DB and MARKETBRAIN_DB.settings and MARKETBRAIN_DB.settings[key] ~= nil then
    return MARKETBRAIN_DB.settings[key]
  end
  return Config.DEFAULTS[key]
end

function Config.Set(key, value)
  MARKETBRAIN_DB = MARKETBRAIN_DB or {}
  MARKETBRAIN_DB.settings = MARKETBRAIN_DB.settings or {}
  MARKETBRAIN_DB.settings[key] = value
end
